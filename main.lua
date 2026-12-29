-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Reading profile: learns how you read. This file is the plugin as KOReader sees
it: it forwards events to the recorder, makes the menu and asks before anything is
deleted. The work is done in readingprofile_recorder.lua and, for the page,
readingprofile_profile.lua.
]]

local BD = require("ui/bidi")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local time = require("ui/time")
local _ = require("readingprofile_l10n")
local T = require("ffi/util").template

local constants = require("readingprofile_constants")
local display = require("readingprofile_display")
local phrases = require("readingprofile_phrases")
local recorder = require("readingprofile_recorder")

local ReadingProfile = WidgetContainer:extend{
    name = "readingprofile",
    is_doc_only = false,
}

local SETTINGS_KEY = "readingprofile"
-- Not self.name: KOReader makes "readerreadingprofile" of that in a book.
local MENU_ID = "readingprofile"
local PLUGIN_DIR = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
local ENV = _.env()

local function settings()
    local saved = G_reader_settings:readSetting(SETTINGS_KEY)
    return type(saved) == "table" and saved or {}
end

local function save(name, value)
    local saved = settings()
    saved[name] = value
    G_reader_settings:saveSetting(SETTINGS_KEY, saved)
end

-- Never nil: KOReader's menu can't draw an entry without a text.
local function say(key) return phrases.text(key, nil, ENV) or key end

-- Whether the file is there, with all of it.
local function write_file(path, text)
    local file = io.open(path, "wb")
    if not file then return false end
    local ok = file:write(text)
    return file:close() and ok and true or false
end

-- Runs what belongs to the page or the opening line. The recorder never notices if
-- it fails.
local function safely(place, fn, ...)
    local ok, result = pcall(fn, ...)
    if ok then return result end
    logger.warn("ReadingProfile: problem in", place, tostring(result):match("[%w_]+%.lua:%d+") or "")
    return nil
end

local PROBLEMS = {
    busy = _("The reading history is in use right now. Please try again in a moment."),
    newer_version = _("This reading history was made by a newer version of the plugin. Please update the plugin."),
    not_a_history = _("The reading history file on this device isn't one this plugin can read. It was left as it is."),
    cant_save = _("Can't save your reading right now. It is tried again while you read."),
    write_failed = _("The file couldn't be saved. Is there enough free space?"),
    full = _("There isn't enough free space on this device. Nothing was changed."),
}

-- Why there is no history to show.
local function show_problem()
    local _running, problem = recorder.is_running()
    UIManager:show(InfoMessage:new{
        text = PROBLEMS[problem] or _("Your reading history can't be opened right now. Please try again in a moment."),
    })
end

-- KOReader calls this when we are switched off or deleted in its Plugin management. It goes on
-- making us for every book and list of files until it is restarted.
function ReadingProfile:stopPlugin()
    if self.opening then safely("the opening line", self.opening.close, self.opening) end
    recorder.switch_off()
    self:giveBarsBack()
    -- Not by require: the files may be gone already.
    local simpleui = package.loaded["readingprofile_simpleui"]
    if simpleui then safely("the home screen", simpleui.refresh) end
end

-- Also if there was nobody whom KOReader could tell.
function ReadingProfile:isSwitchedOff()
    local disabled = G_reader_settings:readSetting("plugins_disabled")
    if type(disabled) == "table" and disabled[ReadingProfile.name] and not recorder.is_switched_off() then
        self:stopPlugin()
    end
    return recorder.is_switched_off()
end

-- All that KOReader tells us, and the actions, come through here.
function ReadingProfile:handleEvent(event)
    if self:isSwitchedOff() then return end
    return WidgetContainer.handleEvent(self, event)
end

function ReadingProfile:init()
    if self:isSwitchedOff() then return end
    -- Nothing saved yet: it has just been installed. false: it had to wait, see introduce.
    local is_new = G_reader_settings:hasNot(SETTINGS_KEY) or settings().installed == false
    local ok, err = pcall(function()
        recorder.start(self.version)
        if self.ui.document then self.recorder = recorder.new(self.ui) end
    end)
    if not ok then
        logger.warn("ReadingProfile: can't start", tostring(err):match("[%w_]+%.lua:%d+") or "")
    end
    -- By itself, so that recording goes on without it.
    if self.recorder then
        ok, err = pcall(function()
            self.display = display.new(self.ui, self.recorder)
            self.recorder.listener = self.display
        end)
        if not ok then
            logger.warn("ReadingProfile: no chapter time", tostring(err):match("[%w_]+%.lua:%d+") or "")
        end
    end
    safely("the place in the menu", function() self:findPlace() end)
    self.ui.menu:registerToMainMenu(self)
    self:onDispatcherRegisterActions()
    if lfs.attributes(PLUGIN_DIR .. "/readingprofile_simpleui.lua", "mode") == "file" then
        safely("the home screen", function() require("readingprofile_simpleui").register(self) end)
    end
    safely("the menu of a book", function() require("readingprofile_files").register(self.ui.document ~= nil) end)
    if is_new and recorder.is_on() then
        UIManager:tickAfterNext(function() self:introduce() end)
    end
    if self.recorder and self.ui.registerPostReaderReadyCallback then
        self.ui:registerPostReaderReadyCallback(function()
            self.recorder.after_sleep = function(asleep_s) self:afterSleep(asleep_s) end
            if settings().opening == false or self.ui.reloading then return end
            self.opening = safely("the opening line", function()
                return require("readingprofile_opening").wait(self.ui, self.recorder)
            end)
        end)
    end
end

-- After a long sleep with the book open, only the line about drifting off may come.
function ReadingProfile:afterSleep(asleep_s)
    if settings().opening == false then return end
    safely("the opening line", function()
        local opening = require("readingprofile_opening")
        local slept = opening.is_long(asleep_s) and self.recorder:slept_view()
        if not slept then return end
        -- What was counted of a new book is still of use, and goes on.
        local sampler = self.opening and self.opening.sampler
        if self.opening then self.opening:stop() end
        self.opening = opening.wait(self.ui, self.recorder, slept)
        self.opening.sampler = sampler
    end)
end

-- In Tools, below KOReader's own reading statistics. KOReader's order is a table that
-- all of its menus share; an entry that isn't in it goes to the end of Tools, by its
-- sorting_hint. If the reader's own order file names our entry anywhere, that counts.
function ReadingProfile:findPlace()
    local kind = self.ui.document and "reader" or "filemanager"
    local order = require("ui/elements/" .. kind .. "_menu_order")
    if type(order.tools) ~= "table" then return end
    local function has_ours(menus)
        for _i, list in pairs(menus) do
            for _j, id in ipairs(type(list) == "table" and list or {}) do
                if id == MENU_ID then return true end
            end
        end
        return false
    end
    if has_ours(order) or has_ours(require("ui/menusorter"):readMSSettings(kind)) then return end
    local at = #order.tools + 1
    for i = #order.tools, 1, -1 do
        local id = order.tools[i]
        if id == "statistics" then
            at = i + 1
            break
        end
        -- Else above the first line across.
        if id:match("^%-%-%-+$") then at = i end
    end
    table.insert(order.tools, at, MENU_ID)
end

function ReadingProfile:onDispatcherRegisterActions()
    local function add(name, event, key, section)
        Dispatcher:registerAction(name, { category = "none", event = event, title = say(key), [section] = true })
    end
    add("readingprofile_open", "ShowReadingProfile", "action.open", "general")
    add("readingprofile_left", "ShowReadingTimeLeft", "action.left", "reader")
    add("readingprofile_bar", "ToggleReadingChapterEnd", "action.bar", "reader")
    add("readingprofile_book", "ShowReadingBook", "action.book", "general")
    add("readingprofile_sittings", "ShowReadingSittings", "action.sittings", "general")
    add("readingprofile_save", "SaveReadingHistory", "action.save", "general")
end

function ReadingProfile:onShowReadingTimeLeft()
    if not self.ui.document then return end
    safely("the time left", function()
        local is_shown, why = require("readingprofile_opening").show_now(self.ui)
        if is_shown then return end
        if why == "error" then return show_problem() end
        local key = why == "busy" and "page.busy" or recorder.is_running() and "left.early" or "left.not_recorded"
        UIManager:show(InfoMessage:new{ text = say(key), timeout = 4 })
    end)
    return true
end

function ReadingProfile:onToggleReadingChapterEnd()
    if not self.ui.document then return end
    safely("the chapter line", function()
        local is_off = display.place() == "off"
        self:setPlace(display.toggled_place())
        Notification:notify(say(is_off and "bar.on" or "bar.off"))
    end)
    return true
end

function ReadingProfile:onShowReadingProfile()
    self:openPage()
    return true
end

-- file: a book that isn't open. Without it the open one, or the last one.
function ReadingProfile:onShowReadingBook(file)
    safely("the book", function()
        require("readingprofile_profile").open_book(self.ui, type(file) == "string" and file or nil,
            { no_history = show_problem })
    end)
    return true
end

function ReadingProfile:onShowReadingSittings()
    safely("the sittings", function()
        require("readingprofile_profile").last_day(self.ui, { no_history = show_problem })
    end)
    return true
end

function ReadingProfile:onSaveReadingHistory()
    safely("a copy", function() self:export(false) end)
    return true
end

-- Only listens: returning something would keep the event from everyone after us.
for _i, event in ipairs(recorder.events) do
    ReadingProfile["on" .. event] = function(self, ...)
        if self.recorder then self.recorder:handle(event, ...) end
        if self.opening then
            if event == "PageUpdate" then safely("the opening line", self.opening.turned, self.opening) end
            if event == "CloseDocument" then safely("the opening line", self.opening.close, self.opening) end
        end
        if event == "ReaderFooterVisibilityChange" and self.recorder then self.recorder:tell("bar_changed") end
        if event == "CloseDocument" then self:giveBarsBack(true) end
    end
end

-- The recorder sees to it when it stops. But it may never have started, or have
-- given up on the chapter time, and KOReader's bar must be right all the same.
function ReadingProfile:giveBarsBack(is_closing)
    if self.display then pcall(self.display.give_back, self.display, is_closing) end
end

-- Menu ------------------------------------------------------------------------

-- Where someone looks for files: the folder with their books, if there is one.
local function export_folder()
    for _i, folder in ipairs({ G_reader_settings:readSetting("home_dir") or false,
        Device.home_dir or false }) do
        if folder and lfs.attributes(folder, "mode") == "directory" then return folder end
    end
    return DataStorage:getFullDataDir()
end

-- True if the file is there.
function ReadingProfile:export(share_safe)
    local name = os.date(share_safe and "reading-history-to-share-%Y-%m-%d-%H%M%S.jsonl"
        or "reading-history-%Y-%m-%d-%H%M%S.jsonl")
    local path = export_folder():gsub("/$", "") .. "/" .. name
    local wait = InfoMessage:new{ text = _("Saving your reading history…") }
    UIManager:show(wait)
    UIManager:forceRePaint()
    local ok, err = recorder.export(path, share_safe)
    UIManager:close(wait)
    UIManager:show(InfoMessage:new{
        text = ok and T(_("Your reading history was saved as:\n\n%1"), BD.filepath(path))
            or PROBLEMS[err] or _("Your reading history couldn't be saved."),
    })
    return ok
end

-- Two tables, so two files. Both or none.
function ReadingProfile:saveSpreadsheet()
    safely("saving a spreadsheet", function()
        local history, why = recorder.profile()
        if not history then
            if why == "busy" then return UIManager:show(InfoMessage:new{ text = say("page.busy") }) end
            return show_problem()
        end
        if not history.snap.first_day then
            return UIManager:show(InfoMessage:new{ text = _("Nothing has been recorded yet.") })
        end
        local csv = require("readingprofile_csv")
        local base = export_folder():gsub("/$", "") .. os.date("/reading-%%s-%Y-%m-%d-%H%M%S.csv")
        local days, books = base:format("days"), base:format("books")
        local ok = write_file(days, csv.days(history.snap)) and write_file(books, csv.books(history.snap))
        if not ok then
            os.remove(days)
            os.remove(books)
        end
        UIManager:show(InfoMessage:new{
            text = ok and T(_("Your reading was saved as two files, one with your days and one with your books:\n\n%1\n\n%2"),
                BD.filepath(days), BD.filepath(books)) or PROBLEMS.write_failed,
        })
    end)
end

-- KOReader's own window for choosing a file; the rest happens in readingprofile_import.lua.
function ReadingProfile:bringBack()
    safely("bringing back a copy", function()
        UIManager:show(require("ui/widget/pathchooser"):new{
            select_directory = false,
            path = export_folder(),
            file_filter = function(name) return name:lower():match("%.jsonl$") ~= nil end,
            onConfirm = function(copy)
                safely("bringing back a copy", function()
                    local path = recorder.file()
                    if not path then return show_problem() end
                    local now_ts, offset = recorder.wall()
                    -- With `today` dates of other years name the year.
                    local env = setmetatable({ today = math.floor((now_ts + 60 * offset) / 86400) }, { __index = ENV })
                    local kept
                    require("readingprofile_import").ask(copy, { history = path, states = recorder.LEARNED,
                        sqlite = require("lua-ljsqlite3/init"), now_ts = now_ts,
                        now_ms = function() return time.to_ms(time.now()) end,
                        say = function(key, values) return phrases.text(key, values, env) end,
                        release = function()
                            local keep = export_folder():gsub("/$", "")
                                .. os.date("/reading-history-replaced-%Y-%m-%d-%H%M%S.jsonl")
                            local ok, result = false, nil
                            safely("pausing", function() ok, result = recorder.pause(keep) end)
                            kept = ok and result and keep or nil
                            return ok, kept and BD.filepath(kept) or not ok and result or nil
                        end,
                        resume = function(has_changed)
                            if kept and not has_changed then os.remove(kept) end
                            safely("going on", recorder.resume, has_changed)
                            safely("clearing the facts", function() require("readingprofile_api").clear() end)
                        end })
                end)
            end,
        })
    end)
end

function ReadingProfile:openPage()
    safely("opening the page", function()
        require("readingprofile_profile").open(self.ui, {
            copy = function(share_safe) self:export(share_safe) end,
            no_history = show_problem,
        })
    end)
end

function ReadingProfile:showRecorded()
    safely("what is recorded", function() require("readingprofile_profile").recorded(self.ui) end)
end

-- Once, after installing.
function ReadingProfile:introduce()
    if settings().installed then return end
    -- An old history that can't be opened: nothing would be recorded. It is said at
    -- the first start after that is mended. A new history costs nothing here.
    local _history, why = recorder.profile()
    if why == "error" or not recorder.is_running() then
        save("installed", false)
        return
    end
    save("installed", true)
    UIManager:show(ConfirmBox:new{
        text = say("ask.installed"),
        cancel_text = say("menu.what"),
        cancel_callback = function() self:showRecorded() end,
        ok_text = say("ask.ok"),
        -- A tap beside it would count as the left button.
        dismissable = false,
    })
end

-- Deleting ----------------------------------------------------------------------

-- book_id nil: everything. True if it is gone; then a second result says that traces
-- of it are still in a file that can't be changed at the moment.
function ReadingProfile:forget(book_id)
    local wait = InfoMessage:new{ text = _("Deleting…") }
    UIManager:show(wait)
    UIManager:forceRePaint()
    local ok, err = recorder.forget(book_id)
    UIManager:close(wait)
    if not ok then
        UIManager:show(InfoMessage:new{
            text = PROBLEMS[err] or _("It couldn't be deleted. Nothing was changed. Please try again in a moment."),
        })
        return ok, false
    end
    -- What a home screen shows may name the book.
    safely("clearing the facts", function() require("readingprofile_api").clear() end)
    if err == "files_left" then
        UIManager:show(InfoMessage:new{
            text = _("It was deleted, but an old file couldn't be cleaned up. Please delete once more after restarting KOReader."),
        })
    end
    return ok, err == "files_left"
end

-- done(): when all of it is gone.
function ReadingProfile:askDeleteAll(done)
    local box
    box = ConfirmBox:new{
        text = say("ask.delete_all"),
        cancel_text = say("ask.cancel"),
        ok_text = say("ask.delete"),
        -- So that "Copy first" comes back here.
        keep_dialog_open = true,
        ok_callback = function()
            UIManager:close(box)
            local ok, is_partly_left = self:forget()
            if ok and done then done() end
            if ok and not is_partly_left then
                UIManager:show(InfoMessage:new{
                    text = _("Your reading history was deleted. Copies you saved yourself are still there."),
                })
            end
        end,
        other_buttons = { { { text = say("ask.copy_first"), callback = function() self:export(false) end } } },
        other_buttons_first = true,
    }
    UIManager:show(box)
end

-- book: from the snapshot. done(is_partly_left): when it is gone.
function ReadingProfile:askDeleteBook(book_id, book, done)
    local title = book.title ~= "" and book.title or nil
    -- Without a title it is "this book" only if it is the one that is open.
    if not title and not (self.recorder and self.recorder.book_id == book_id) then title = false end
    UIManager:show(ConfirmBox:new{
        text = require("readingprofile_profile").text({ "ask.delete_book",
            { title = title, read_s = book.read_s, days = book.reading_days } }, ENV),
        cancel_text = say("ask.cancel"),
        ok_text = say("ask.delete"),
        ok_callback = function()
            local ok, is_partly_left = self:forget(book_id)
            if ok then done(is_partly_left) end
        end,
    })
end

function ReadingProfile:deleteThisBook()
    safely("deleting a book", function()
        local history, why = recorder.profile()
        local book = history and history.book_id and history.snap.books[history.book_id]
        if book then
            return self:askDeleteBook(history.book_id, book, function(is_partly_left)
                if is_partly_left then return end
                UIManager:show(InfoMessage:new{ text = _("What was recorded about this book was deleted.") })
            end)
        end
        if why == "error" then return show_problem() end
        UIManager:show(InfoMessage:new{
            text = why == "busy" and say("page.busy") or _("Nothing has been recorded about this book."),
        })
    end)
end

function ReadingProfile:deleteOtherBook()
    safely("deleting a book", function()
        require("readingprofile_profile").choose_book(self.ui, say("menu.delete"), function(book_id, book, window)
            self:askDeleteBook(book_id, book, function() window:reload() end)
        end, show_problem)
    end)
end

function ReadingProfile:switch(on, touchmenu)
    recorder.set_on(on, self.recorder)
    if not on then self:giveBarsBack() end
    if touchmenu then touchmenu:updateItems() end
end

function ReadingProfile:setPlace(place)
    if self.recorder and self.recorder.listener then
        self.recorder:tell("set_place", place)
    else
        display.save_place(place)
    end
end

function ReadingProfile:setStops(is_on)
    if self.recorder and self.recorder.listener then
        self.recorder:tell("set_stops", is_on)
    else
        save("stops", is_on)
    end
end

-- One choice: where the line with the time left in the chapter stands, and on the
-- page at which edge.
function ReadingProfile:lineItem(key, place, align, help_text, separator)
    return {
        text = say(key),
        help_text = help_text,
        radio = true,
        separator = separator,
        checked_func = function()
            return display.place() == place and (not align or display.align() == align)
        end,
        callback = function()
            if align then
                -- Chosen again it goes on to set_place, which says what is in the way.
                if display.place() == place and display.align() ~= align and self.recorder and self.recorder.listener then
                    return self.recorder:tell("set_align", align)
                end
                display.save_align(align)
            end
            self:setPlace(place)
        end,
    }
end

-- What is set now, in the entry itself.
function ReadingProfile:lineState()
    local place = display.place()
    if place ~= "page" then return say("menu.line_" .. place) end
    if self.display and self.display:no_room() then return say("menu.line_no_room") end
    return say("menu.line_" .. display.align())
end

-- All that has to do with what is kept: recording, copies, deleting.
-- Made anew each time it is opened: some entries come and go.
function ReadingProfile:historyItems()
    local items
    -- The list on the screen, after a change.
    local function redraw(touchmenu)
        if not touchmenu or touchmenu.item_table ~= items then return end
        touchmenu.item_table = self:historyItems()
        touchmenu:updateItems()
    end
    items = {
        {
            text_func = function()
                local _running, problem = recorder.is_running()
                return problem == "cant_save" and _("Record my reading: can't save right now")
                    or say("menu.record")
            end,
            -- Whether it really runs, not only whether it is wanted.
            checked_func = function() return (recorder.is_running()) end,
            callback = function(touchmenu)
                local running, problem = recorder.is_running()
                if not running and not problem then return self:switch(true, touchmenu) end
                local question = say("ask.stop_recording")
                -- Also with a problem: stopping must always be possible.
                UIManager:show(ConfirmBox:new{
                    text = problem and (PROBLEMS[problem] or PROBLEMS.cant_save) .. "\n\n" .. question or question,
                    cancel_text = say("ask.cancel"),
                    ok_text = say("ask.stop"),
                    ok_callback = function() self:switch(false, touchmenu) end,
                })
            end,
            keep_menu_open = true,
        },
        {
            text = say("menu.elsewhere"),
            help_text = _("Adds the time you read on other devices to your profile. It comes from KOReader's own reading statistics, once they are synced: with KOReader's cloud sync, in the settings of its reading statistics, or with the KOReader plugin of the Readest app. The time left still follows how you read on this device."),
            checked_func = recorder.counts_elsewhere,
            callback = function() save("elsewhere", not recorder.counts_elsewhere()) end,
        },
        {
            text = say("menu.what"),
            callback = function() self:showRecorded() end,
            separator = true,
        },
        {
            text = say("menu.copy_all"),
            help_text = _("A file with your full reading history: books, pages and times. Keep it private."),
            callback = function() self:export(false) end,
            keep_menu_open = true,
        },
        {
            text = say("menu.copy_safe"),
            help_text = _("The same file without titles, authors, chapter names and word counts, and with days instead of exact times."),
            callback = function() self:export(true) end,
            keep_menu_open = true,
        },
        {
            text = say("menu.csv"),
            help_text = T(_("One file with your last %1 days, one line for each, and one with your books and their titles. Keep them private. To move your history to another device, use the copy for backup."),
                constants.defaults.PROFILE_KEEP_DAYS),
            callback = function() self:saveSpreadsheet() end,
            keep_menu_open = true,
            separator = true,
        },
        {
            text = say("menu.this_book"),
            enabled_func = function() return self.recorder ~= nil and self.recorder.book_id ~= nil end,
            callback = function() self:deleteThisBook() end,
            keep_menu_open = true,
        },
        {
            text = say("menu.other_book"),
            callback = function() self:deleteOtherBook() end,
        },
        {
            text = say("menu.everything"),
            callback = function(touchmenu)
                self:askDeleteAll(function() redraw(touchmenu) end)
            end,
            keep_menu_open = true,
        },
    }
    -- On a new device, where most people read a little before they look for this, or after
    -- deleting everything.
    if safely("the menu", recorder.is_little) then
        items[6].separator = nil
        table.insert(items, 7, {
            text = say("menu.import"),
            help_text = _("Puts a copy for backup, from this or another device, in the place of the history here. Only while there are fewer than 3 days of reading here."),
            callback = function() self:bringBack() end,
            separator = true,
        })
    end
    -- Hardly anyone has files of their own.
    if recorder.uses_own_models() then
        table.insert(items, 4, {
            text = say("menu.models_back"),
            help_text = _("You put a model file of your own into the plugin's folder. This goes back to what came with the plugin. Your history stays."),
            enabled_func = function() return recorder.uses_own_models() end,
            callback = function(touchmenu)
                recorder.use_built_in_models()
                if touchmenu then touchmenu:updateItems() end
            end,
            keep_menu_open = true,
            separator = true,
        })
    end
    return items
end

function ReadingProfile:addToMainMenu(menu_items)
    local on_page = _("In the bottom margin of the page. Only books such as EPUB have one, not PDF files.")
    local items = {
        {
            text = say("menu.open"),
            callback = function() self:openPage() end,
        },
        {
            text = say("menu.left_in_book"),
            enabled_func = function() return (recorder.is_running()) end,
            callback = function() self:onShowReadingTimeLeft() end,
        },
        {
            text_func = function() return self:lineState() end,
            help_text = _("Shows how long the rest of the chapter will probably take you, from the speed you read at."),
            enabled_func = function() return (recorder.is_running()) end,
            sub_item_table = {
                self:lineItem("menu.left", "page", "left", on_page),
                self:lineItem("menu.center", "page", "center", on_page),
                self:lineItem("menu.right", "page", "right", on_page),
                self:lineItem("menu.status_bar", "bar", nil,
                    _("In KOReader's own status bar, in its font. The bar has to be visible, and to show this item. KOReader's Status bar menu has more settings for it: “External content” switches it on and off, and “Arrange items in status bar” moves it.")),
                self:lineItem("menu.header", "header", nil,
                    _("In KOReader's top bar, in its font and size. Only books such as EPUB have one. It has to be on: it is called “Alt status bar”, in the menu at the bottom of the page.")),
                self:lineItem("menu.off", "off", nil, nil, true),
                {
                    text = say("menu.touch"),
                    help_text = _("Only under the text. A tap on the words shows what lies ahead: when you'll finish the chapter, the next good place to stop, the next chapter and the book. A long press lets you choose where to stop, and the line counts down to it."),
                    enabled_func = function() return display.place() == "page" end,
                    checked_func = function() return settings().touch ~= false end,
                    callback = function() save("touch", settings().touch == false) end,
                },
                {
                    text = say("menu.stops"),
                    help_text = _("Only under the text, and only in a long chapter: a break that is printed in the book, or in English books the end of a scene. To find it, the plugin reads ahead in the chapter. Nothing of the text is saved."),
                    enabled_func = function() return display.place() == "page" end,
                    checked_func = display.wants_stops,
                    callback = function() self:setStops(not display.wants_stops()) end,
                },
            },
        },
        {
            text = say("menu.opening"),
            enabled_func = function() return (recorder.is_running()) end,
            checked_func = function() return settings().opening ~= false end,
            callback = function() save("opening", settings().opening == false) end,
        },
        {
            text = say("menu.files"),
            help_text = _("A long press on a book in KOReader's file browser, or in its lists of books, then shows how long it will probably take you. For a book you haven't opened, the plugin looks into the file and counts a part of the text. That works with EPUB."),
            enabled_func = function() return (recorder.is_running()) end,
            checked_func = function() return settings().files ~= false end,
            callback = function() save("files", settings().files == false) end,
            separator = true,
        },
        {
            text = say("menu.history"),
            sub_item_table_func = function() return self:historyItems() end,
        },
    }
    -- Only a book has time left.
    if not self.ui.document then table.remove(items, 2) end
    items[self.ui.document and 2 or 1].separator = true
    menu_items[MENU_ID] = { text = say("menu.title"), sorting_hint = "tools", sub_item_table = items,
        enabled_func = function() return not self:isSwitchedOff() end }
end

return ReadingProfile
