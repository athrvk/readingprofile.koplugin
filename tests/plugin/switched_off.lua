-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Switched off in KOReader's Plugin management. KOReader goes on making our plugin for every
-- book and list of files until it is restarted, and must get nothing from it.
local DataStorage = require("datastorage")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")
-- After the fixture: it sets up what KOReader needs before its windows.
local Event = require("ui/event")
local FileManager = require("apps/filemanager/filemanager")
local Loader = require("pluginloader")
local UIManager = require("ui/uimanager")
local util = require("util")

-- Of its own: nobody has opened these books yet.
local DIR = DataStorage:getDataDir() .. "/switched_off"
require("libs/libkoreader-lfs").mkdir(DIR)

local function open(name) return reader.open_new(books.path(DIR, name)) end

local function read(pages)
    for _ = 1, pages do
        reader.wait(40)
        reader.swipe("west")
    end
    for _ = 1, 20 do reader.run_timers(2.5) end
end

local function close_files()
    if FileManager.instance then FileManager.instance:onClose() end
end

local function show_files()
    close_files()
    FileManager:showFiles(DIR)
    reader.pump()
    return FileManager.instance
end

local function settings() return util.tableDeepCopy(G_reader_settings:readSetting("readingprofile")) end

-- Our entry in the menu of a book, as KOReader's file browser asks for it.
local function book_menu()
    local row = (FileManager.file_dialog_added_buttons or {})[1]
    return row and row(books.path(DIR, "hindi"), true) ~= nil
end

-- What of KOReader is wrapped while we record.
local function functions()
    return { UIManager.show, UIManager.suspend, UIManager.quit, UIManager.event_handlers.__default__ }
end

-- Where the time left stands: on the page, in the status bar, in the top bar.
local function places(ui)
    local line = ui.readingprofile.display.page_line
    return { page = line and line.text and 1 or nil, bar = ui.view.footer.additional_footer_content[1] and 1,
        header = ui.crelistener.additional_header_content[1] and 1 }
end

-- The line of a plugin in Plugin management.
local function untick()
    for _, item in ipairs(Loader:genPluginManagerSubItem()[2].sub_item_table) do
        if item.text == "readingprofile" then return item.callback() end
    end
    error("we aren't in Plugin management")
end

local OFF = {
    unticked = untick,
    dialog = function()
        Loader:genPluginManagerSubItem()
        Loader:showPluginDialog(Loader.all_plugins[1], { updateItems = function() end })
        for widget in UIManager:topdown_widgets_iter() do
            if widget.buttons then return widget.buttons[1][1].callback() end
        end
    end,
    -- Never by KOReader's own button: it deletes the folder these tests are in. The files are
    -- gone before we hear of it, and KOReader saves nothing.
    deleted = function()
        local path = package.path
        package.path = path:gsub(TEST_ROOT:gsub("%p", "%%%0") .. "/%?%.lua;?", "")
        Loader:stopPluginInstance(Loader:getPluginInstance("readingprofile"))
        package.path = path
    end,
    -- KOReader knows of no instance to tell. It is noticed with the next touch.
    untold = function()
        Loader.loaded_plugins.readingprofile = nil
        untick()
        reader.swipe("west")
    end,
}

return {
    ["switched off in Plugin management: all is saved once, then nothing until the restart"] = function()
        local show_info = Loader.show_info
        Loader.show_info = false -- no question about restarting
        local ok, err = pcall(each_case, {
            -- how, with a book open, where the time left stands, our own switch
            { "unticked", true, "page" },
            { "unticked", true, "bar" },
            { "unticked", true, "header" },
            { "unticked", true, "page", false },
            { "unticked", false, "page" },
            { "dialog", true, "page" },
            { "deleted", true, "page" },
            { "untold", true, "page" },
            { "untold", false, "page" },
        }, function(case)
            local how, has_book, line, recording = unpack(case)
            G_reader_settings:saveSetting("plugins_disabled", {})
            Loader.all_plugins = nil
            FileManager.removeFileDialogButtons(FileManager, "readingprofile")
            close_files()
            reader.start_plugin()
            local plain = functions()
            G_reader_settings:saveSetting("readingprofile", { line_hint = true, line_no_page = true, installed = true,
                line = line, recording = recording })
            local ui = open("novel")
            read(5)
            if not has_book then
                reader.close()
                ui = show_files()
            end
            local is_on, menu = recording ~= false, {}
            ui.readingprofile:addToMainMenu(menu)
            assert_eq(book_menu(), is_on, "before")
            if has_book then assert_eq(places(ui), is_on and { [line] = 1 } or {}, "before") end

            -- As if the introduction still had to come.
            local ours = settings()
            ours.installed = false
            G_reader_settings:saveSetting("readingprofile", ours)
            OFF[how]()
            for _ = 1, 20 do reader.run_timers(2.5) end
            local rows, kept = reader.rows(), settings()
            assert_eq({ kept.recording, kept.line }, { recording, line }, "the reader's own settings")
            assert_eq(#rows.page_view, is_on and 6 or 0, "with the page that was open")
            assert_eq(menu.readingprofile.enabled_func and menu.readingprofile.enabled_func(), false, "our menu")
            assert_eq(functions(), plain, "KOReader's functions")
            if has_book then
                assert_eq(places(ui), {}, "the time left")
                read(3)
                reader.close()
            end

            -- The next views, and what a gesture may be set to.
            for _, view in ipairs({ show_files, function() return open("hindi") end }) do
                local next_ui = view()
                read(3)
                assert_eq(book_menu(), false)
                for _, event in ipairs({ "ShowReadingProfile", "ShowReadingBook", "ToggleReadingChapterEnd",
                    "ShowReadingTimeLeft" }) do
                    reader.input(function() next_ui:handleEvent(Event:new(event)) end)
                end
                assert_eq(UIManager:getTopmostVisibleWidget() == next_ui, true, "no window of ours")
                assert_eq(require("readingprofile_api").facts(), { is_recording = false })
                close_files()
            end
            assert_eq(reader.stop_plugin(), rows, "nothing is written")
            assert_eq(settings(), kept)

            -- Ticked again, and KOReader restarted.
            G_reader_settings:delSetting("plugins_disabled")
            kept.installed = true
            G_reader_settings:saveSetting("readingprofile", kept)
            reader.start_plugin(true)
            open("hindi")
            read(3)
            assert_eq(#reader.stop_plugin().page_view, #rows.page_view + (is_on and 4 or 0), "ticked again")
        end)
        G_reader_settings:delSetting("plugins_disabled")
        Loader.all_plugins, Loader.show_info = nil, show_info
        close_files()
        reader.close()
        if not ok then error(err, 0) end
    end,
}
