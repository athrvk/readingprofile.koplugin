-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
A line in the menu that a long press on a book opens, in KOReader's file browser, history,
collections and search: how long the book takes this reader.

    files.register(has_book)    call it whenever KOReader makes our plugin. With a book open
                                the chapter line loads the history

KOReader's contract is FileManager:addFileDialogButtons: a function that gets the file and
returns a row of buttons, or nil.
]]

local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local _ = require("readingprofile_l10n")
local phrases = require("readingprofile_phrases")
local recorder = require("readingprofile_recorder")

local ROW = "readingprofile"
local PLACES = { "apps/filemanager/filemanager", "apps/filemanager/filemanagerhistory",
    "apps/filemanager/filemanagercollection", "apps/filemanager/filemanagerfilesearcher" }
-- After KOReader has started: then the history is loaded, so that a long press needn't wait.
local REST_S = 0.5

local files = {}

--[[
    known    { key, history }: the last answer of recorder.profile(). Which books are read
             changes only while one is open
]]
local known

local function say(key, values)
    return phrases.text(key, values, require("readingprofile_profile").env()) or key
end

local function is_wanted()
    local settings = G_reader_settings:readSetting("readingprofile")
    return recorder.is_running() and not (type(settings) == "table" and settings.files == false)
end

local function history()
    local ts, offset = recorder.wall()
    local last = require("readhistory").hist[1] or {}
    local key = table.concat({ math.floor((ts + 60 * offset) / 86400), last.time or "", last.file or "" }, "\n")
    -- With a book open it changes all the time.
    local reader = package.loaded["apps/reader/readerui"]
    if known and known.key == key and not (reader and reader.instance) then return known.history end
    local found, why = recorder.profile()
    known = found and { key = key, history = found } or nil
    return found, why
end

function files.forget() known = nil end

local function text_of(found)
    if found.finished_day then return say("file.done", { day = found.finished_day }) end
    if not found.left_s then return found.id and say("file.known") or nil end
    return say(found.is_new and "file.new" or "file.left", { left_s = found.left_s })
end

local function tell(text) UIManager:show(InfoMessage:new{ text = text }) end

-- A book with a history has a page of its own.
local function show(file, found)
    if not found then return tell(say("file.unknown")) end
    if found.id then
        for _i, name in ipairs({ "apps/reader/readerui", "apps/filemanager/filemanager" }) do
            local class = package.loaded[name]
            local ours = class and class.instance and class.instance.readingprofile
            if ours then return ours:onShowReadingBook(file) end
        end
        return
    end
    local lines, time = { text_of(found) .. "." }, found.time
    if time then lines[2] = say(time.is_evening and "file.evenings" or "file.days", { days = time.days }) end
    lines[#lines + 1] = say("file.rough")
    tell(table.concat(lines, "\n\n"))
end

local function guarded(fn, ...)
    local ok, result = pcall(fn, ...)
    if ok then return result end
    require("readingprofile_profile").report("the menu of a book", result)
    return nil
end

local function close_menu()
    local top = UIManager:getTopmostVisibleWidget()
    if top and top.buttons and not top.covers_fullscreen then UIManager:close(top) end
end

local function ask(file)
    local now, why = history()
    if not now then return tell(say(why == "busy" and "page.busy" or "file.unknown")) end
    show(file, require("readingprofile_other").of(file, now))
end

local function row(file, is_file)
    if not is_file or not is_wanted() then return nil end
    local text, action
    if recorder.is_loaded() then
        local now = history()
        local found = now and require("readingprofile_other").of(file, now)
        text = found and text_of(found)
        action = function() show(file, found) end
    elseif file:lower():find("%.epub$") then
        -- Reading the history first would hold up the menu.
        text = say("file.ask")
        action = function() ask(file) end
    end
    return text and { { text = text, callback = function()
        guarded(close_menu)
        guarded(action)
    end } } or nil
end

local function load()
    local reader = package.loaded["apps/reader/readerui"]
    if not (reader and reader.instance) then guarded(history) end
end

function files.register(has_book)
    local FileManager = require("apps/filemanager/filemanager")
    if type(FileManager.addFileDialogButtons) ~= "function" then return end
    for _i, name in ipairs(PLACES) do
        local ok, place = pcall(require, name)
        -- A second time it does nothing.
        if ok and type(place) == "table" then
            FileManager.addFileDialogButtons(place, ROW, function(...) return guarded(row, ...) end)
        end
    end
    if not has_book and is_wanted() then
        recorder.when_ready(function()
            UIManager:unschedule(load)
            UIManager:scheduleIn(REST_S, load)
        end)
    end
end

return files
