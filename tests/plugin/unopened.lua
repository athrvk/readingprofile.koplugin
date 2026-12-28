-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Books that aren't open: how long they take, the line in the menu of a book, and the
-- windows and actions that lead to them.
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")
local FileManager = require("apps/filemanager/filemanager")
local ReaderUI = require("apps/reader/readerui")
local UIManager = require("ui/uimanager")

local DIR = DataStorage:getDataDir() .. "/unopened_"

local made = {}
local function book(name)
    local file = DIR .. name .. (name:match("pdf") and ".pdf" or ".epub")
    if not made[file] then books[name](file) end
    made[file] = true
    return file
end

local function plainly(text)
    return (text:gsub("\u{2068}", ""):gsub("\u{2069}", ""):gsub("\u{00A0}", " "))
end

local function rest() for _ = 1, 8 do reader.run_timers(3) end end

-- Three evenings with a book, so that the pace is settled. Gives how far it came.
local function read(file, days, pages)
    local place
    for _ = 1, days or 3 do
        local ui = reader.open(file)
        for _ = 1, pages or 25 do
            reader.wait(40)
            reader.swipe("west")
        end
        place = ui:getCurrentPage() / ui.document:getPageCount()
        reader.close()
        reader.wait(86400 - 40 * (pages or 25))
    end
    return place
end

local function start()
    reader.start_plugin()
    require("readhistory").hist = {}
    for file in pairs(made) do
        if DocSettings:hasSidecarFile(file) then DocSettings:open(file):purge() end
    end
end

-- The plugin again, in the file browser: only what is on the disk is known.
local function restart()
    reader.stop_plugin()
    -- The rows of the last start would ask the plugin that is gone.
    FileManager.removeFileDialogButtons(FileManager, "readingprofile")
    local recorder = reader.start_plugin(true)
    recorder.start("0.0.1-test")
    require("readingprofile_files").register()
    rest()
    return recorder
end

-- The rows our plugin puts into the menu of this file, as KOReader asks for them.
local function rows_for(file, is_file)
    local found = {}
    for _, added in ipairs(FileManager.file_dialog_added_buttons or {}) do
        local row = added(file, is_file ~= false, nil)
        if row then found[#found + 1] = row end
    end
    return found
end

local function line_for(file)
    local rows = rows_for(file)
    return rows[1] and plainly(rows[1][1].text) or nil, rows[1] and rows[1][1].callback, #rows
end

local function top() return UIManager:getTopmostVisibleWidget() end

return {
    ["the words of a book, from a look into its file"] = function()
        local peek = require("readingprofile_peek")
        each_case({
            { "a novel", file = "novel", lang = "en", off = 0.12 },
            { "short stories", file = "stories", lang = "en", off = 0.12 },
            { "Hindi", file = "hindi", lang = "hi", off = 0.15 },
            { "a PDF has no text of known size", file = "pdf" },
        }, function(case)
            local size = peek.size(book(case.file))
            if not case.lang then return assert_eq(size, nil) end
            assert_eq(size and size.lang, case.lang)
            -- KOReader's own renderer counts the same book.
            reader.start_plugin()
            local ui = reader.open_new(book(case.file))
            local units = require("readingprofile_textstats").count(ui.document:getTextFromXPointers(
                ui.document:getPageXPointer(1), ui.document:getPageXPointer(ui.document:getPageCount())), case.lang)
            reader.stop_plugin()
            local real = require("readingprofile_classify").units(units)
            assert_eq(math.abs(size.units / real - 1) <= case.off, true, size.units .. " for " .. real)
        end)
        assert_eq(peek.size(DIR .. "not_there.epub"), nil)
        local broken = DIR .. "broken.epub"
        local file = io.open(broken, "w") file:write("no zip") file:close()
        assert_eq(peek.size(broken), nil)
    end,

    ["a long press on a book: its time, once your pace is known"] = function()
        start()
        local novel, other, pdf = book("novel"), book("stories"), book("pdf")
        read(novel)
        restart()
        assert_eq((line_for(other) or ""):match("^About .+ to read at your pace$") ~= nil, true, line_for(other))
        assert_eq((line_for(novel) or ""):match("^About .+ left at your pace$") ~= nil, true, line_for(novel))
        each_case({
            { "one row, however often we are made", got = select(3, line_for(other)), want = 1 },
            { "a folder", got = #rows_for(DIR, false), want = 0 },
            { "a PDF that was never read", got = #rows_for(pdf), want = 0 },
            { "a file that is gone", got = #rows_for(DIR .. "gone.epub"), want = 0 },
        }, function(case) assert_eq(case.got, case.want) end)

        -- A tap: a message for a new book, its page for one that was read.
        select(2, line_for(other))()
        assert_eq(top().text:find("Estimated from the text", 1, true) ~= nil, true)
        UIManager:close(top())

        -- SimpleUI's menu isn't one of KOReader's dialogs, and hands over its own way to close.
        local closed = 0
        for _, added in ipairs(FileManager.file_dialog_added_buttons) do
            local row = added(other, true, nil, function() closed = closed + 1 end)
            if row then row[1].callback() end
        end
        assert_eq(closed, 1)
        UIManager:close(top())

        -- What KOReader knows of a book read before us counts too.
        local saved = DocSettings:open(other)
        saved:saveSetting("percent_finished", 0.5)
        saved:flush()
        assert_eq((line_for(other) or ""):match("left at your pace$") ~= nil, true)
        saved:saveSetting("summary", { status = "complete" })
        saved:flush()
        assert_eq(line_for(other), nil)

        -- Another history, as after an import: the answers of the old one are gone.
        reader.recorder.profile = function() return nil, "error" end
        assert_eq((line_for(novel) or ""):match("left at your pace$") ~= nil, true)
        require("readingprofile_api").clear()
        assert_eq(line_for(novel), nil)

        G_reader_settings:saveSetting("readingprofile", { files = false })
        assert_eq(#rows_for(novel), 0, "switched off")
        reader.stop_plugin()
    end,

    ["the first days: what is missing is said, then a first guess"] = function()
        each_case({
            { "a few pages", days = 1, pages = 2, new = "^How long will it take me%?$", known = "^Your history with this book$",
                says = "It isn’t known yet" },
            { "an evening", days = 1, pages = 25, new = "^About .+ to read at your pace$", known = "^About .+ left at your pace$",
                says = "This is a first guess" },
        }, function(case)
            start()
            read(book("novel"), case.days, case.pages)
            restart()
            local text, tap = line_for(book("stories"))
            assert_eq(tostring(text):match(case.new) ~= nil, true, text)
            assert_eq(tostring(line_for(book("novel"))):match(case.known) ~= nil, true, line_for(book("novel")))
            assert_eq(#rows_for(book("pdf")), 0)
            tap()
            assert_eq(top().text:find(case.says, 1, true) ~= nil, true, top().text)
            UIManager:close(top())
            reader.stop_plugin()
        end)
    end,

    ["the time left is the same with the book open and closed"] = function()
        start()
        local novel = book("novel")
        read(novel)
        local recorder = restart()
        local other = require("readingprofile_other")
        local closed = assert(other.of(novel, assert(recorder.profile())))
        reader.open(novel)
        rest()
        local data = assert(require("readingprofile_profile").load(ReaderUI.instance))
        local open_s = assert(data.parts.left).left_s
        assert_eq(line_for(novel), "Your history with this book", "its own page knows better")
        assert_eq(math.abs(closed.left_s / open_s - 1) < 0.2, true, closed.left_s .. " / " .. open_s)
        reader.stop_plugin()
    end,

    ["the actions open their page, with a book and without"] = function()
        start()
        local novel = book("novel")
        read(novel)
        restart()
        local profile = require("readingprofile_profile")
        local function title(window)
            rest()
            local text = window:view().spec.title
            UIManager:close(window)
            return text and plainly(text)
        end
        local title_of_book = title(profile.open_book({}, novel, {}))
        assert_eq(title(profile.open_book({}, nil, {})), title_of_book, "the last one")
        assert_eq(title(profile.open_book({}, book("stories"), {})), "Reading profile", "never read")
        assert_eq(title(profile.last_day({}, {})) ~= nil, true)
        local ui = reader.open(novel)
        assert_eq(title(profile.open_book(ui, nil, {})), title_of_book, "the open one")
        for _, name in ipairs({ "onShowReadingBook", "onShowReadingSittings" }) do
            assert_eq(ui.readingprofile[name](ui.readingprofile), true)
            local page
            for widget in UIManager:topdown_widgets_iter() do
                if widget.name == "readingprofile_page" then page = page or widget end
            end
            assert_eq(page ~= nil, true, name)
            UIManager:close(page)
        end
        reader.stop_plugin()
    end,
}
