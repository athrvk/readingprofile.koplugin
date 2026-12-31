-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
A real KOReader reader for the recorder tests: real documents, windows and
events, drawn into memory. Time doesn't pass by itself, for the plugin's clocks
(reader.boot, reader.wall) or for KOReader's timers: the test moves it.

    local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")
    local ui = reader.open(path)     opens a book and draws it
    reader.pump()                    runs what is due, as KOReader's loop does
    reader.wait(seconds)             moves the clocks of the test
    reader.tap(x, y), reader.swipe(direction), reader.key()
    reader.close()

    local recorder = reader.start_plugin()   our plugin, with an empty history
    local rows = reader.stop_plugin()        rows.page_view[1].awake_s ...
]]

local ffi = require("ffi")
ffi.cdef("int setenv(const char *name, const char *value, int overwrite);")
for name, value in pairs({ SDL_VIDEODRIVER = "offscreen", SDL_VIDEO_DRIVER = "offscreen",
    EMULATE_READER_W = "600", EMULATE_READER_H = "800" }) do
    ffi.C.setenv(name, value, 1)
end

G_reader_settings:saveSetting("quickstart_shown_version", 999999999999)
G_reader_settings:saveSetting("color_rendering", false)
G_reader_settings:saveSetting("cre_partial_rerendering", false)
G_reader_settings:saveSetting("language", "en")

-- KOReader's clock for its timers and for measuring stands still unless a test moves
-- it: how much is done in one go must not depend on how busy this PC is. Every look
-- at it costs a microsecond, so that waiting for it comes to an end.
local time = require("ui/time")
local clock = time.now()
local function now()
    clock = clock + 1
    return clock
end
time.now, time.monotonic, time.monotonic_coarse = now, now, now

local Device = require("device")
require("document/canvascontext"):init(Device)
require("ui/bidi").setup("en")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Key = require("device/key")
local PluginLoader = require("pluginloader")
local ReaderUI = require("apps/reader/readerui")
local UIManager = require("ui/uimanager")

-- Two things that take a fifth of the time, and that no test needs: pages are drawn into memory,
-- but not sent on to a window that nobody sees; and KOReader cleans up all its memory twice before
-- it opens a book. Here it does so for every tenth.
Device.screen._render = function() end
local DocumentRegistry = require("document/documentregistry")
local open_document, clean_up, opened = DocumentRegistry.openDocument, collectgarbage, 0
function DocumentRegistry:openDocument(...)
    opened = opened + 1
    if opened % 10 ~= 0 then rawset(_G, "collectgarbage", function() return 0 end) end
    local ok, doc = pcall(open_document, self, ...)
    rawset(_G, "collectgarbage", clean_up)
    if not ok then error(doc, 0) end
    return doc
end

local reader = { boot = 5000, wall = 1767225600, utc_offset_min = 330 }

-- The plugins to load; KOReader's own ones stay out.
function reader.use_plugins(plugins)
    PluginLoader.enabled_plugins = plugins
    PluginLoader.disabled_plugins = {}
    PluginLoader.loaded_plugins = {}
end

function reader.wait(seconds)
    reader.boot = reader.boot + seconds
    reader.wall = reader.wall + seconds
end

-- Something that takes this long on a slow device.
function reader.spend(ms) clock = clock + time.ms(ms) end

-- One round of UIManager:handleInput, without waiting for input.
function reader.pump()
    for _ = 1, 50 do
        UIManager:_checkTasks()
        UIManager:_repaint()
        if not UIManager._task_queue_dirty then return end
    end
    error("KOReader never comes to rest")
end

-- Runs timers that are due within `seconds`. The clock of the timers doesn't move.
function reader.run_timers(seconds)
    local limit = time.now() + time.s(seconds)
    for _, task in ipairs(UIManager._task_queue) do
        if task.time <= limit then task.time = 0 end
    end
    reader.pump()
end

-- What KOReader does with one batch of input: an event, or a function that does
-- what a touch would have done. The key is one that no window knows.
function reader.input(event)
    UIManager.event_hook:execute("InputEvent")
    if type(event) ~= "table" then
        UIManager:handleInputEvent(Event:new("KeyRelease", Key:new("F24", {})))
        if event then event() end
    else
        UIManager:handleInputEvent(event)
    end
    reader.pump()
end

-- A batch in which nobody touched anything: something the device says, as an
-- event, the name of one, or a function that does what KOReader would do.
function reader.device(event)
    UIManager.event_hook:execute("InputEvent")
    if type(event) == "function" then
        event()
    elseif event then
        UIManager:handleInputEvent(event)
    end
    reader.pump()
end

function reader.gesture(ges)
    local pos = ges.pos or { x = 500, y = 400 }
    ges.pos = Geom:new{ x = pos.x, y = pos.y, w = 0, h = 0 }
    ges.time = time.now()
    reader.input(Event:new("Gesture", ges))
end

function reader.tap(x, y)
    reader.gesture({ ges = "tap", pos = { x = x or 500, y = y or 400 } })
end

function reader.swipe(direction)
    reader.gesture({ ges = "swipe", direction = direction or "west", distance = 300 })
end

function reader.open(path)
    ReaderUI:showReader(path)
    for _ = 1, 5 do reader.run_timers(0.5) end
    assert(ReaderUI.instance, "the book didn't open")
    return ReaderUI.instance
end

-- Opens a book as new: KOReader would go back to the last page. Its list of
-- books must forget it too, or KOReader gives this book the checksum of the last
-- new one.
function reader.open_new(path)
    require("docsettings"):open(path):purge()
    require("ui/widget/booklist").resetBookInfoCache(path)
    return reader.open(path)
end

function reader.close()
    local ui = ReaderUI.instance
    if ui then ui:onClose() end
    -- Windows a test left open.
    for i = #UIManager._window_stack, 1, -1 do
        local window = UIManager._window_stack[i]
        if window then UIManager:close(window.widget) end
    end
    UIManager._task_queue = {}
end

-- The plugin ------------------------------------------------------------------

local DB = require("datastorage"):getSettingsDir() .. "/readingprofile.sqlite3"
reader.db_path = DB
local real_quit = UIManager.quit

-- Loads the modules again, as a start of KOReader does. keep: with the history
-- that is there. prepare(recorder) runs before the plugin is made.
function reader.start_plugin(keep, prepare)
    reader.close() -- a test that failed may have left it open
    if not keep then
        os.remove(DB)
        -- The hints about the chapter line would lie on the first book of a test.
        G_reader_settings:saveSetting("readingprofile", { line_hint = true, line_no_page = true })
    end
    for name in pairs(package.loaded) do
        if name:match("^readingprofile_") then package.loaded[name] = nil end
    end
    UIManager.quit = real_quit
    local recorder = require("readingprofile_recorder")
    recorder.boot = function() return reader.boot end
    recorder.wall = function() return reader.wall, reader.utc_offset_min end
    recorder.offset_at = function() return reader.utc_offset_min end
    if prepare then prepare(recorder) end
    local plugin = dofile(TEST_ROOT .. "/main.lua")
    plugin.path, plugin.name, plugin.version = TEST_ROOT, "readingprofile", "0.0.1-test"
    reader.use_plugins({ plugin })
    reader.recorder = recorder
    return recorder
end

-- Every row of the history file, by table.
function reader.rows()
    local s = assert(require("readingprofile_store").open(DB, require("lua-ljsqlite3/init"), {}))
    local tables = {}
    for name in pairs(require("readingprofile_schema").tables) do
        if name ~= "meta" and name ~= "model_state" then
            tables[name] = assert(s:rows(name, 0, 1e6))
        end
    end
    s:close()
    return tables
end

function reader.stop_plugin()
    reader.close()
    reader.recorder.stop()
    UIManager.quit = real_quit
    return reader.rows()
end

return reader
