-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
"My reading history" in the menu: a history leaves one device and comes back on another,
by the entries a reader taps and KOReader's own window for choosing a file. How a copy is
read, and what a bad one does, is tested in import.lua.
]]
local DataStorage = require("datastorage")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")
-- After the fixture: it sets up what KOReader needs before its windows.
local FileManager = require("apps/filemanager/filemanager")

local FOLDER = DataStorage:getDataDir() .. "/copies"
local BRING_BACK = "Bring back a saved copy…"

local function top() return UIManager:getTopmostVisibleWidget() end

local function open(name) return reader.open_new(books.path(DataStorage:getDataDir(), name)) end

local function read(pages)
    for _ = 1, pages do
        reader.wait(40)
        reader.swipe("west")
    end
end

local function close_files()
    if FileManager.instance then FileManager.instance:onClose() end
end

-- What stands under "My reading history", as KOReader's menu gets it. Without a book (ui) in
-- its list of files.
local function history_menu(ui)
    if not ui and not FileManager.instance then
        FileManager:showFiles(FOLDER)
        reader.pump()
    end
    local entries = {}
    ;(ui or FileManager.instance).readingprofile:addToMainMenu(entries)
    local menu = entries.readingprofile.sub_item_table
    local touchmenu = { item_table = menu[#menu].sub_item_table_func(), updateItems = function() end }
    local names = {}
    function touchmenu.names()
        for i in ipairs(names) do names[i] = nil end
        for i, item in ipairs(touchmenu.item_table) do names[i] = item.text or item.text_func() end
        return names
    end
    function touchmenu.tap(name)
        for i, text in ipairs(touchmenu.names()) do
            if text == name then return reader.input(function() touchmenu.item_table[i].callback(touchmenu) end) end
        end
        error("no entry " .. name, 2)
    end
    function touchmenu.has(name)
        for _, text in ipairs(touchmenu.names()) do if text == name then return true end end
        return false
    end
    return touchmenu
end

local function press(box, button)
    reader.input(function()
        box[button]()
        UIManager:close(box)
    end)
end

local function files(pattern)
    local list = {}
    for name in lfs.dir(FOLDER) do
        if name:match(pattern) then list[#list + 1] = FOLDER .. "/" .. name end
    end
    table.sort(list)
    return list
end

local function content(path)
    local file = assert(io.open(path, "rb"))
    local text = file:read("*a")
    file:close()
    return text
end

local function plain(text) return (text:gsub("\194\160", " "):gsub("\226\129[\166-\169]", "")) end

-- Taps the entry, chooses the file, and gives what the reader sees next.
local function choose(menu, path)
    menu.tap(BRING_BACK)
    local chooser = top()
    assert_eq(chooser.path, require("ffi/util").realpath(FOLDER), "it begins where our copies are")
    local seen = {}
    for _, item in ipairs(chooser.item_table) do
        if item.is_file then seen[#seen + 1] = item.path:match("[^/]*$") end
    end
    assert_eq(#seen, #files("%.jsonl$"), "only copies are listed: " .. table.concat(seen, ", "))
    reader.input(function() chooser:onMenuHold({ path = path }) end)
    reader.input(function() chooser.button_dialog.buttons[1][2].callback() end)
    for _ = 1, 40 do reader.run_timers(0.1) end
    return top()
end

local function without(rows, column)
    for _, row in ipairs(rows) do row[column] = nil end
    return rows
end

-- KOReader's settings as they were, no files left.
local function with_folder(fn)
    local home = G_reader_settings:readSetting("home_dir")
    lfs.mkdir(FOLDER)
    G_reader_settings:saveSetting("home_dir", FOLDER)
    local ok, err = pcall(fn)
    close_files()
    if home then G_reader_settings:saveSetting("home_dir", home) else G_reader_settings:delSetting("home_dir") end
    for _, path in ipairs(files("^[^.]")) do os.remove(path) end
    lfs.rmdir(FOLDER)
    if not ok then error(err, 0) end
end

return {
    ["a history moves to another device by the menu, and goes on there"] = function()
        with_folder(function()
            reader.start_plugin()
            for day, name in ipairs({ "arabic", "textbook", "mixed" }) do
                local ui = open(name)
                read(6 + day)
                if day == 3 then
                    local menu = history_menu(ui)
                    assert_eq(menu.names(), { "Record my reading", "Count reading on other devices", "What is recorded", "Copy for backup",
                        "Copy to share, without titles", "Save as a spreadsheet",
                        "Delete this book’s history…",
                        "Delete another book’s history…", "Delete all history…" })
                    for _, entry in ipairs({ "Copy for backup", "Copy to share, without titles",
                        "Save as a spreadsheet" }) do
                        menu.tap(entry)
                        UIManager:close(top())
                    end
                end
                reader.close()
                reader.wait(86400)
            end
            local before = reader.stop_plugin()
            -- It was still open when the copy was made.
            assert_eq(table.remove(before.page_view).left_by, "close")
            reader.wait(365 * 86400)
            local days, shelf = content(files("reading%-days")[1]), content(files("reading%-books")[1])
            assert_eq({ select(2, days:gsub("\r\n", "")), select(2, shelf:gsub("\r\n", "")) }, { 4, 4 })
            assert_eq(shelf:find("قارب من ورق", 1, true) ~= nil, true)

            -- The other device: nothing is there, not even a file.
            reader.start_plugin()
            local menu = history_menu()
            assert_eq({ menu.has(BRING_BACK), lfs.attributes(reader.db_path) == nil }, { true, true }, "looking makes no file")
            local backup = files("history%-20.*jsonl")[1]
            assert_eq(plain(choose(menu, files("to%-share")[1]).text):find("made to share", 1, true) ~= nil, true)
            UIManager:close(top())
            local box = choose(menu, backup)
            assert_eq(plain(box.text), "Bring this copy back?\n\n3 books\n3 days with reading\n"
                .. "From 1 January 2026 to 3 January 2026")
            press(box, "cancel_callback")
            assert_eq(#reader.rows().book, 0, "a no")
            press(choose(menu, backup), "ok_callback")
            for _ = 1, 40 do reader.run_timers(0.1) end
            assert_eq(plain(top().text):find("Your history is back, with 3 days of reading", 1, true), 1)
            UIManager:close(top())
            assert_eq({ history_menu().has(BRING_BACK), UIManager._prevent_standby_count }, { false, 0 })

            close_files()
            open("poems")
            read(3)
            local after = reader.stop_plugin()
            assert_eq({ #after.book, #after.page_view }, { 4, #before.page_view + 4 }, "it goes on")
            for i, row in ipairs(before.page_view) do assert_eq(after.page_view[i], row) end
            after.book[4] = nil
            assert_eq(without(after.book, "imported"), without(before.book, "imported"))
        end)
    end,

    ["bringing back is offered while there is little here, and only then"] = function()
        with_folder(function()
            each_case({
                -- what, days with reading, then, offered
                { "a new device", 0, nil, true },
                { "a book was opened and closed", 0, "opened", true },
                { "a book is open, on the second day", 2, nil, true },
                { "and on the third", 3, nil, false },
                { "all of it deleted, in the open book", 3, "delete", true },
                { "recording is off", 1, "off", true },
                { "recording is off, after three days", 3, "off", false },
            }, function(case)
                local recorder = reader.start_plugin()
                local ui
                for day = 1, case[2] do
                    if day > 1 then
                        reader.close()
                        reader.wait(86400)
                    end
                    ui = open(({ "nested", "hindi", "stories" })[day])
                    read(4)
                end
                if case[3] == "opened" then
                    open("nested")
                    reader.close()
                end
                local menu = history_menu(ui)
                if case[3] == "delete" then
                    menu.tap("Delete all history…")
                    reader.input(function() top().ok_callback() end)
                    UIManager:close(top())
                elseif case[3] == "off" then
                    recorder.set_on(false, ui.readingprofile.recorder)
                    menu = history_menu(ui)
                end
                assert_eq(menu.has(BRING_BACK), case[4])
                recorder.set_on(true)
                close_files()
                reader.stop_plugin()
            end)
        end)
    end,

    ["a little that was read here gives way, and nothing of it comes back"] = function()
        with_folder(function()
            reader.start_plugin()
            for _, name in ipairs({ "poems", "hindi", "long_title" }) do
                open(name)
                read(8)
                reader.close()
                reader.wait(86400)
            end
            reader.recorder.export(FOLDER .. "/backup.jsonl", false)
            local copied = reader.rows()
            reader.stop_plugin()

            each_case({
                -- what, how it ends, with this in between
                { "in the open book", "replaced", "open" },
                { "in the list of files", "replaced", "closed" },
                { "where a book was only opened", "replaced", "glance" },
                { "while recording is off", "replaced", "off" },
                { "a no", "no", "open" },
                { "cancelled while it writes", "cancelled", "open" },
                { "KOReader is closed while it writes", "quit", "closed" },
                { "the folder of the copies can't be written", "refused", "open" },
            }, function(case)
                local _, how, state = unpack(case)
                local recorder = reader.start_plugin()
                local ui = open("novel")
                local views, gone = 1, "less than a minute of reading"
                if state ~= "glance" then
                    read(45)
                    for _ = 1, 20 do reader.run_timers(2.5) end
                    read(3)
                    views, gone = 49, "32 minutes, on 1 day"
                end
                if state == "closed" or state == "glance" then
                    reader.close()
                    ui = nil
                elseif state == "off" then
                    recorder.set_on(false, ui.readingprofile.recorder)
                end
                local box = choose(history_menu(ui), FOLDER .. "/backup.jsonl")
                assert_eq((plain(box.text):gsub("From [^\n]*", "From …")), "Replace the history on this device with this copy?\n\n3 books\n"
                    .. "3 days with reading\nFrom …\n\nWhat was recorded here goes away: "
                    .. gone .. ". It is saved as a file first.")
                local rename = os.rename
                if how == "refused" then os.rename = function() return nil, "no" end end
                press(box, how == "no" and "cancel_callback" or "ok_callback")
                os.rename = rename
                local kept = files("replaced")
                assert_eq(#kept, (how == "no" or how == "refused") and 0 or 1)
                if how == "cancelled" or how == "quit" then
                    reader.run_timers(0.1)
                    if how == "cancelled" then press(top(), "cancel_callback") end
                elseif how == "replaced" then
                    for _ = 1, 40 do reader.run_timers(0.1) end
                    local text = plain(top().text)
                    assert_eq({ text:find("Your history is back, with 3 days", 1, true), text:sub(-#kept[1]) },
                        { 1, kept[1] })
                    assert_eq(content(kept[1]):find("page_view", 1, true) ~= nil, true)
                end
                if how == "refused" then
                    assert_eq(top().text:find("What was recorded here couldn’t be saved as a file", 1, true), 1)
                end
                assert_eq(UIManager._prevent_standby_count, how == "quit" and 1 or 0)
                if how ~= "quit" and how ~= "no" then UIManager:close(top()) end
                if how ~= "quit" and how ~= "replaced" then assert_eq(#files("replaced"), 0) end
                if state == "off" then
                    reader.input(function() recorder.set_on(true, ui.readingprofile.recorder) end)
                end
                local since = reader.wall
                if ui then
                    reader.wait(5)
                    read(45)
                    for _ = 1, 200 do reader.run_timers(2.5) end
                    read(1)
                end
                close_files()
                local after = reader.stop_plugin()
                for _, path in ipairs(files("replaced")) do
                    local count = select(2, content(path):gsub('"type":"page_view"', ""))
                    assert_eq(count, views, "with the page that was open")
                    os.remove(path)
                end
                if how == "quit" then
                    UIManager:allowStandby() -- it is another KOReader now
                    -- The next start clears away what was half written.
                    assert_eq(lfs.attributes(reader.db_path .. ".new", "mode"), "file")
                    reader.start_plugin(true)
                    open("novel")
                    reader.stop_plugin()
                end
                assert_eq(lfs.attributes(reader.db_path .. ".new"), nil)
                if how ~= "replaced" then
                    assert_eq({ #after.book, after.page_view[1].start_ts < since }, { 1, true })
                    assert_eq(#after.page_view >= (ui and 94 or 49), true, "it goes on")
                    return
                end
                for name, rows in pairs(copied) do
                    if name ~= "book" then
                        for i, row in ipairs(rows) do assert_eq(after[name][i], row, name) end
                        if name == "coverage" then
                            assert_eq(after[name][#rows + 1].kind, state == "off" and "plugin_off" or "plugin_on")
                        end
                        for i = #rows + 1, #after[name] do
                            local ts = after[name][i].start_ts or after[name][i].ts
                            assert_eq(not ts or ts >= since, true, name .. " of what is gone")
                        end
                    end
                end
                assert_eq({ #after.book, #after.page_view }, { ui and 4 or 3, #copied.page_view + (ui and 47 or 0) })
                if not ui then return end
                assert_eq(after.page_view[#copied.page_view + 1].entered_by, "open")
                assert_eq({ after.book[4].text_language, after.toc_snapshot[#after.toc_snapshot].book_id }, { "en", 4 },
                    "all that belongs to the open book")
                -- What was learned is what these rows teach, and nothing else.
                local s = assert(require("readingprofile_store").open(reader.db_path, require("lua-ljsqlite3/init"), {}))
                local panel = require("readingprofile_panel")
                local want = panel.new(nil, {}, require("readingprofile_constants").defaults)
                for _, book in ipairs(after.book) do want:set_language(book.id, book.text_language) end
                for _, row in ipairs(after.page_view) do want:learn(row) end
                local jsonl = require("readingprofile_jsonl")
                assert_eq(s:get_state("speed"), jsonl.decode(jsonl.encode(want:states().speed)))
                assert_eq(s:get_state("profile_type"), nil)
                s:close()
            end)
        end)
    end,
}
