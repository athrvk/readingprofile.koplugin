-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Watches KOReader and writes the reading history. The only file that knows
KOReader's documents, windows and events; main.lua forwards the events.

    recorder.start()                   once KOReader runs
    r = recorder.new(ui)               one per open document
    r:handle("PageUpdate", ...)        any event in recorder.events
    recorder.is_on(), recorder.set_on(on, r)
    recorder.switch_off(), recorder.is_switched_off()    in KOReader's Plugin management:
                                       nothing more until KOReader restarts
    recorder.is_running() -> running, file problem
    recorder.export(path, share_safe) -> ok, err, rows
    recorder.profile(is_all) -> what the profile page is made from | nil, "busy" | "error"
                                       is_all: with reading on other devices, up to now
    recorder.when_ready(callback)      once it can answer without a long wait
    recorder.keep(kept) -> ok, err     what the page wants to remember
    recorder.last_views(count) -> rows, kept    the page views written last
    r:slept_view() -> row | nil        the open page, if the device has slept on it
    r.after_sleep = function(asleep_s) called at every wake with the book open
    recorder.forget(book_id) -> ok, err    deletes a book; nil: everything
                                       The last four: docs/contracts-profile.md

Three rules shape this file:

- Reading is never disturbed. All of our code runs in protect(), and nothing
  here returns a value to KOReader's event loop.
- At a page turn only small things happen. Counting text, writing and
  relearning wait until the new page has been drawn.
- There is no polling and no wakeup. Things are noticed when KOReader says
  something: an event, an input, a page being drawn.
]]

local DataStorage = require("datastorage")
local Device = require("device")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local md5 = require("ffi/sha2").md5
local time = require("ui/time")
local classify = require("readingprofile_classify")
local backmatter = require("readingprofile_backmatter")
local constants = require("readingprofile_constants")
local elsewhere = require("readingprofile_elsewhere")
local finish = require("readingprofile_finish")
local language = require("readingprofile_language")
local pageview = require("readingprofile_pageview")
local jsonl = require("readingprofile_jsonl")
local scroll = require("readingprofile_scroll")
local store = require("readingprofile_store")
local tally = require("readingprofile_tally")
local textstats = require("readingprofile_textstats")

local C = constants.defaults

local SETTINGS_KEY = "readingprofile"
local FILE_NAME = "readingprofile.sqlite3"
local PLUGIN_DIR = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."

-- How long a hint about a sleep or wake is believed, in seconds.
local HINT_S = 10
-- Where in a book its language is looked up, how long that waits each time, and the bytes
-- below which these pages are taken for pictures.
-- Picture books and comics as PDF often have a few stray words that a machine has read into
-- them. If most of these places have fewer than so many, all pages are pictures. Tuned on
-- comics, scans and text PDFs: most stray ones are below, the thinnest poems above, at 46.
local FEW_WORDS, WORD_REST_S, WORD_PLACES = 35, 0.3, { 0.5, 0.3, 0.7, 0.4, 0.6, 0.2, 0.8, 0.35, 0.65 }
-- A scan can take a second for each: so many that are slow and have no text at all are enough.
local SLOW_BLANKS = 3
local SAMPLE_PLACES, SAMPLE_REST_S, MIN_SAMPLE = { 0.3, 0.5, 0.7 }, 0.3, 300
-- The sums behind the profile are saved after this many page views, and only when
-- nobody is waiting: for years of reading they are large. What a crash costs is read
-- again from the history.
local SAVE_SUMS_VIEWS = 50
-- Someone who asks for the profile waits this long at most, before they are told to.
local PROFILE_WAIT_MS = 40
-- The saved sums are read after so long without a touch.
local LOAD_AFTER_S = 2
-- Rows in the first slice of old ones, before it is known how long they take.
local FIRST_ROWS = 10
local KEPT_KEY = "profile_type"
local SHELF_KEY = "models"
-- KOReader's own statistics, and what is read of them in one go at first. Both clocks
-- are asked at the same page turn: so many seconds may lie between the answers.
local STATISTICS_FILE, STATISTICS_ROWS, CLOCKS_APART_S = "statistics.sqlite3", 40, 2
-- Seconds between the slices of a long chapter list, and before what was learned is saved.
local TOC_BREAK_S, STATES_REST_S = 0.1, 0.3
-- Pages seen for less than this many seconds are being flipped through.
local FLIP_S = 2
-- Of a stretch in a scrolled scan with a few pages of text, or the other way round: a
-- smaller share is no reason to leave it out.
local MIXED = 0.1

local recorder = {
    -- The saved states that are made from the pages: gone when a page is, and made again.
    -- By name, so that they go even if a module of theirs is missing.
    LEARNED = { "speed", "panel", "sessionend", tally.NAME },
    events = { "ReaderReady", "PreserveCurrentSession", "CloseDocument", "PageUpdate", "PosUpdate",
        "DocumentRerendered", "DocumentPartiallyRerendered", "TocReset", "EndOfBook", "Gesture",
        "AnnotationsModified", "Suspend", "Resume", "Charging", "NotCharging", "NetworkConnected",
        "NetworkDisconnected", "FrontlightStateChanged", "ReaderFooterVisibilityChange",
        "ToggleNightMode", "SetNightMode", "SetDimensions" },
}

-- The clocks, replaced by tests. boot: seconds that also pass during sleep.
function recorder.boot()
    return time.to_s(time.boottime_or_realtime_coarse())
end

function recorder.wall()
    local now = os.time()
    local utc = os.date("!*t", now)
    utc.isdst = os.date("*t", now).isdst
    return time.to_s(time.realtime_coarse()), math.floor(os.difftime(now, os.time(utc)) / 60 + 0.5)
end

local function precise_ms()
    return time.to_s(time.monotonic()) * 1000
end

-- Problems --------------------------------------------------------------------

local problems = { logged = {}, in_a_row = {}, parts_off = {} }

-- Without these a view would be wrong, not only poorer. Any other part is
-- switched off by itself when it keeps failing.
local NEEDED = { open = true, PageUpdate = true, PosUpdate = true, DocumentRerendered = true,
    ReaderReady = true, CloseDocument = true, Suspend = true, Resume = true, input = true, flush = true }

-- Forward declarations: the shared history and the recorder that is running.
local history
local active

-- One log line and one coverage row per place and run. The text of an error can
-- hold a path or a title, so only the place in the code is logged.
local function report(place, err)
    if problems.logged[place] then return end
    problems.logged[place] = true
    logger.warn("ReadingProfile: problem in", place, tostring(err):match("[%w_]+%.lua:%d+") or "")
    if history.store then pcall(history.coverage, history, "recorder_error", place) end
end

-- No recording until the next book is opened.
local function turn_off()
    pcall(report, "turned_off")
    history.off = true
    history:drop_askers()
    local r = active
    active = nil
    if r then r.pv, r.windows = nil, {} end
    -- Later: one of our own wrappers or KOReader's drawing may be running right now.
    UIManager:nextTick(function()
        if r then pcall(r.release, r) end
        if history.off then pcall(history.flush, history) end
    end)
end

-- Every book starts with everything on.
local function turn_on()
    history.off = nil
    problems.in_a_row, problems.parts_off = {}, {}
end

-- Runs our own code. Errors stay here; too many in a row at one place switch
-- that part off for this document, or recording if it can't do without.
local function protect(place, fn, ...)
    if problems.parts_off[place] or history.off and place ~= "stop" then return nil end
    local ok, result = pcall(fn, ...)
    if ok then
        problems.in_a_row[place] = nil
        return result
    end
    pcall(report, place, result)
    problems.in_a_row[place] = (problems.in_a_row[place] or 0) + 1
    if problems.in_a_row[place] >= C.MAX_ERRORS then
        if NEEDED[place] then turn_off() else problems.parts_off[place] = true end
    end
    return nil
end

-- Recording goes on without a model. One that failed may be half changed, so it
-- isn't used or saved again in this run; the state in the file stays as it is.
local function with_model(fn, ...)
    local ok, result = pcall(fn, ...)
    if ok then return result end
    report("model", result)
    local version, id = history.model and history.model.version, history.learning_id
    history.model, history.relearn, history.learning_id = nil, nil, nil
    history.waits_for_files, history.trial, history.has_extras = nil, nil, false
    history.sittings = nil
    if id then pcall(history.pass_over, history, id, version) end
    return nil
end

-- The same for the sums behind the profile.
local function with_tally(fn, ...)
    local ok, result = pcall(fn, ...)
    if ok then return result end
    report("profile", result)
    history.tally, history.behind, history.fresh = nil, nil, {}
    history.has_lost_tally = true
    history:drop_askers()
    return nil
end

-- And for the model files: without them the values in the code are used.
local function with_shelf(fn, ...)
    local ok, result, more = pcall(fn, ...)
    if ok then return result, more end
    report("models", result)
    history.shelf, history.trial, history.has_extras = false, nil, false
    return nil
end

-- Wrapped KOReader functions ----------------------------------------------------

-- layers[object][name]: our function around the original, while we listen. If
-- another plugin has wrapped it since, ours can't be taken out when we stop: it
-- stays as a plain pass-through, and the next book gets a new one on top.
local layers = setmetatable({}, { __mode = "k" })
-- [our function] = its layer. When the other plugin puts ours back later, it is
-- used again, or there would be one more with every book.
local ours = setmetatable({}, { __mode = "kv" })

local function pack(...)
    return { n = select("#", ...), ... }
end

-- before(...) gets the arguments, after(results, ...) the results as well.
-- Neither can change them. Errors of the original go to its caller as always.
local function wrap(object, name, place, before, after)
    if type(object) ~= "table" then return end
    local original = object[name]
    if type(original) ~= "function" then return end
    local layer = ours[original]
    if not layer then
        layer = { raw = rawget(object, name) }
        layer.fn = function(...)
            if layer.before then protect(layer.place, layer.before, ...) end
            if not layer.after then return original(...) end
            local results = pack(original(...))
            -- The original may have ended this recorder.
            if layer.after then protect(layer.place, layer.after, results, ...) end
            return unpack(results, 1, results.n)
        end
        ours[layer.fn] = layer
        object[name] = layer.fn
    end
    layer.place, layer.before, layer.after = place, before, after
    layers[object] = layers[object] or {}
    layers[object][name] = layer
end

local function unwrap(object, name)
    local mine = object and layers[object]
    local layer = mine and mine[name]
    if not layer then return end
    mine[name] = nil
    layer.before, layer.after = nil, nil
    if rawget(object, name) == layer.fn then object[name] = layer.raw end
end

-- The history ---------------------------------------------------------------------

--[[
Everything that outlives a book. There is exactly one, and with it one handle on
the file: a second handle would keep a broken store alive when it has to be
closed and opened again.

    store        the handle, nil while the file can't be opened
    failed       { open, flush }: how often each has failed since it last worked
    generation   goes up with every opened handle; ids of an older one are void
    dirty        rows were added since the last flush
    model        all models (readingprofile_panel); nil if they don't work
    learning_id  the page view that is being learned from right now
    relearn      going through old pages first: { after, limit, books_after, waiting }
    shelf        the model files (readingprofile_models); nil until looked at, false if
                 that failed
    files        the params of those in use
    waits_for_files  they are still being read, so there is no model yet:
                 { waiting = pages read meanwhile }
    has_extras   there may be sittings to learn from, new files to check, or one to try.
                 Only when all else is done
    sittings     learning from the old sittings: { after, limit }
    trial        of a new file: { contest, file, files, after, limit, books_after, new_books,
                 flushes }
    tally        the sums behind the profile (readingprofile_tally); nil until loaded
    behind       reading into it what the file has and it hasn't: { stage, limit,
                 after_book, flushes, predictions, at, count }. nil once it has all
    fresh        rows to be added when the page is drawn, or once the file has been
                 read: { table_name, row }
    unsaved_sums views added to the tally since it was last saved
    flushes      goes up whenever rows were written to the file
    waits_for_load   catching up is due, but the saved sums haven't been read yet
    work_at      `views` when relearning or catching up last went on
    open_ui      KOReader's open book, recorded or not
    askers       who waits for the saved sums, see recorder.when_ready:
                 { callback, ui = the book that was open }
    is_wanted    go on with it without an open book, too: someone waits for it
    last_view_s  how long the view before this one was open
    off          recording is off until the next book, after too many errors
    paused       a saved copy is being brought back: the file belongs to it alone. The
                 recorder of the open book, or true
    stopped      KOReader is on its way out: nothing is written any more
    is_switched_off  in KOReader's Plugin management. `stopped`, but KOReader goes on
    sitting_s    awake time of the finished views in this sitting
    left_at      boot clock when the last view ended
]]
history = {
    path = DataStorage:getSettingsDir() .. "/" .. FILE_NAME,
    generation = 0, views = 0, unsaved_views = 0, perf_views = 0, samples = {},
    failed = { open = 0, flush = 0 }, fresh = {}, flushes = 0, askers = {}, unsaved_sums = 0, sitting_s = 0, skip = 0, next_skip = 1, plugin_version = "unknown",
}

function history:add(table_name, row)
    if not self.store then return nil end
    self.dirty = true
    local id, err = self.store:add(table_name, row)
    if not id then
        report("add_" .. table_name, err)
        return nil
    end
    self:put_aside(table_name, row, id)
    return id
end

-- For the tally. While it is behind, these are the rows the file hasn't got yet.
function history:put_aside(table_name, row, id)
    if not self.tally and not self.behind then return end
    row.id = id
    self.fresh[#self.fresh + 1] = { table_name, row }
end

-- props: what is new or has changed.
function history:book_changed(id, props)
    self.dirty = true
    self:put_aside("book", props, id)
end

function history:coverage(kind, value, ts, offset)
    if not ts then ts, offset = recorder.wall() end
    return self:add("coverage", { ts = ts, utc_offset_min = offset, kind = kind, value = value })
end

function history:perf(kind, median, worst, value)
    local ts, offset = recorder.wall()
    self:add("perf", { ts = ts, utc_offset_min = offset, kind = kind, value_ms = median,
        worst_ms = worst, value = value })
end

function history:sample(kind, ms)
    local list = self.samples[kind] or {}
    self.samples[kind] = list
    list[#list + 1] = ms
end

local function median_of(list)
    local sorted = {}
    for i, value in ipairs(list) do sorted[i] = value end
    table.sort(sorted)
    return sorted[math.ceil(#sorted / 2)], sorted[#sorted]
end

function history:write_perf()
    if self.perf_views < C.PERF_EVERY_VIEWS then return end
    self.perf_views = 0
    for _, kind in ipairs({ "count_page", "flush", "flush_durable", "model_update" }) do
        local list = self.samples[kind]
        if list and list[1] then
            local median, worst = median_of(list)
            self:perf(kind, median, worst, kind == "model_update" and "speed" or nil)
        end
    end
    self.samples = {}
end

-- KOReader knows it on some devices. On a Kindle it doesn't ask, but the system
-- keeps it in a file.
local function firmware()
    local known = Device.firmware_rev
    if known and known ~= "none" then return tostring(known) end
    if Device.isKindle and Device:isKindle() then
        local file = io.open("/etc/prettyversion.txt", "r")
        local line = file and file:read("*l")
        if file then file:close() end
        return line and line:match("%d+%.%d[%d.]*") or "unknown"
    end
    return "unknown"
end

-- What should be written once a day or on change.
function history:write_facts()
    local state, err = self.store:get_state("recorder")
    if err then return end
    state = state or {}
    local changed = false
    local versions = string.format("koreader=%s,firmware=%s,plugin=%s",
        tostring(require("version"):getCurrentRevision()), firmware(), self.plugin_version)
    if state.versions ~= versions then
        self:perf("versions", nil, nil, versions)
        state.versions, changed = versions, true
    end
    local ts, offset = recorder.wall()
    local day = math.floor((ts + 60 * offset) / 86400)
    if state.size_day ~= day then
        local size = require("libs/libkoreader-lfs").attributes(self.path, "size")
        if size then
            self:perf("db_bytes", nil, nil, size)
            state.size_day, changed = day, true
        end
    end
    if changed then self.store:set_state("recorder", state) end
end

function history:open()
    -- Left by a bringing back that was cut off. Not worth a word if it fails.
    pcall(function() require("readingprofile_import").clean(self.path) end)
    local s, err = store.open(self.path, require("lua-ljsqlite3/init"), {
        C = C, plugin_version = self.plugin_version, feature_version = textstats.FEATURE_VERSION,
        now = function() return recorder.wall() end,
        wal = Device.canUseWAL ~= nil and Device:canUseWAL() == true,
    })
    self.error = err
    self.failed.open = s and 0 or self.failed.open + 1
    if not s then
        report("open", err)
        -- Only a lock goes away by itself. The other two stay until a restart.
        self.blocked = err == "newer_version" or err == "not_a_history"
        return nil
    end
    self.store = s
    self.generation = self.generation + 1
    self.dirty = true
    self.model, self.relearn, self.model_loaded = nil, nil, nil
    self.shelf, self.waits_for_files, self.trial, self.has_extras = nil, nil, nil, false
    self.sittings, self.others, self.others_seen, self.others_todo = nil, nil, nil, nil
    self:reset_tally()
    -- Read now, while nothing is waiting: later it would have to be written first.
    self.dom_versions, self.languages = {}, {}
    protect("facts", self.read_dom_versions, self)
    if self.started then
        self:coverage("app_start", nil, self.started.ts, self.started.offset)
        self.started = nil
        self.is_started = true
    end
    protect("facts", self.write_facts, self)
    return s
end

function history:read_dom_versions()
    local after = 0
    repeat
        local books = self.store:rows("book", after, 200) or {}
        for _, book in ipairs(books) do
            self.dom_versions[book.md5] = book.cre_dom_version
            self.languages[book.md5] = book.text_language
            after = book.id
        end
    until #books < 200
end

-- The handle, opened if needed. After a failure the next tries come after 1, 2,
-- 4 ... page views: each may block for half a second.
function history:get(now)
    if self.store then return self.store end
    if self.blocked or self.off or self.stopped or self.paused then return nil end
    if self.skip > 0 and not now then
        self.skip = self.skip - 1
        return nil
    end
    local s = self:open()
    if s then
        self.skip, self.next_skip = 0, 1
    else
        self.skip, self.next_skip = self.next_skip, math.min(self.next_skip * 2, 64)
    end
    return s
end

local LOST = { other_file = true, out_of_step = true }

-- The file is not the one we know any more. This handle is the only one, so
-- closing it lets go of the store, and opening reads what is really there.
function history:recover()
    self.store:close()
    self.store = nil
    if self:get(true) and active then active:attach() end
end

-- Hands the store what was learned. is_idle: nobody is waiting for the device.
function history:put_states(is_idle)
    if self.model and self.model_changed and not self.relearn then
        local states = with_model(self.model.states, self.model)
        for key, state in pairs(states or {}) do self.store:set_state(key, state) end
        for name, err in pairs(self.model and self.model.off or {}) do report("model_" .. name, err) end
        self.model_changed = false
    end
    with_tally(self.feed, self)
    -- Never ahead of the file: its rows are in there, or go there with it.
    if is_idle and self.tally and self.unsaved_sums >= SAVE_SUMS_VIEWS then
        local state = with_tally(self.tally.state, self.tally)
        if state and self.store:set_state(tally.NAME, state) then self.unsaved_sums = 0 end
    end
end

local function flush_states()
    if history.states_wait then protect("flush", history.flush, history) end
end

-- durable: wait until it is safe on the disk. Without it a power cut may cost the
-- last rows, and nobody waits. in_slices: the rows now, what was learned from them a
-- moment later. The other way round it could be ahead of the file.
function history:flush(durable, is_idle, in_slices)
    if not self.store then return false end
    UIManager:unschedule(flush_states)
    self.states_wait = in_slices
    if in_slices then UIManager:scheduleIn(STATES_REST_S, flush_states) end
    self:write_perf()
    local began = precise_ms()
    if not in_slices then self:put_states(is_idle) end
    local ok, err = self.store:flush(durable)
    self:sample(durable and "flush_durable" or "flush", precise_ms() - began)
    self.unsaved_views = 0
    self.failed.flush = ok and 0 or self.failed.flush + 1
    if ok then
        self.dirty = false
        self.flushes = self.flushes + 1
        -- Now they are in the file, and are read from there.
        if self.behind then self.fresh = {} end
        if self.relearn then self.relearn.waiting = {} end
        return true
    end
    report("flush", err)
    if LOST[err] then self:recover() end
    return false, err
end

-- Clock changes show as a jump between the two clocks.
function history:check_clock(t)
    local ts = recorder.wall()
    local gap = ts - t
    if self.clock_gap and math.abs(gap - self.clock_gap) > C.CLOCK_JUMP_S then
        self:coverage("clock_jump", gap - self.clock_gap)
    end
    self.clock_gap = gap
end

-- The model -----------------------------------------------------------------------

-- What is in the two folders. False if what was known of them can't be read.
function history:open_shelf()
    local kept, err = self.store:get_state(SHELF_KEY)
    if err then
        report("get_state", err)
        return false
    end
    self.is_shelf_saved = kept ~= nil
    with_shelf(function()
        self.shelf = require("readingprofile_models").shelf({
            shipped = PLUGIN_DIR .. "/models", own = DataStorage:getDataDir() .. "/readingprofile/models",
            modules = require("readingprofile_panel").takes_files(), kept = kept,
            log = function(text) logger.info("ReadingProfile:", text) end })
        self.shelf:look()
    end)
    return true
end

-- Most readers never have a file, and then there is nothing to write down.
function history:save_shelf()
    if not self.shelf or not self.is_shelf_saved and not self.shelf:has_files() then return end
    self.is_shelf_saved = true
    self.store:set_state(SHELF_KEY, self.shelf:state())
end

-- Called once per opened store, before this session's first page view, and again by
-- wait_slice until the files in use are read. Built-in values must not stand in for them:
-- all that was learned with the files would be thrown away.
function history:load_model(has_old_pages)
    self.model_loaded = true
    local panel = require("readingprofile_panel")
    -- Unreadable is not the same as empty: whatever is there must stay.
    if self.shelf == nil and not self:open_shelf() then return end
    local files = self.shelf and with_shelf(self.shelf.files, self.shelf, not has_old_pages)
    if self.shelf and not files then
        self.waits_for_files = self.waits_for_files or { has_old_pages = has_old_pages, waiting = {} }
        return
    end
    local waits = self.waits_for_files
    self.waits_for_files, self.files = nil, files or {}

    local states = {}
    for _, key in ipairs(panel.KEYS) do
        local state, err = self.store:get_state(key)
        if err then return report("get_state", err) end
        states[key] = state
    end
    local model, missing = panel.new(states, self.files, C)
    self.model, self.model_changed = model, false
    self.sittings, self.has_extras = nil, model.needs_sittings
    if self.shelf then
        self.has_extras = self.has_extras or self.shelf:has_files()
        with_shelf(self.save_shelf, self)
    end

    local after
    if has_old_pages then
        after = missing and 0 or model.upto
        -- Pages that were saved, but not learned from: the model had failed, for example.
        if after and not missing and not (self.store:rows("page_view", after, 1, true) or {})[1] then after = nil end
    end
    local waiting = waits and waits.waiting or {}
    if not after and waiting[1] then after = model.upto or waiting[1].id - 1 end
    if after then self.relearn = { after = after, limit = FIRST_ROWS, books_after = 0, waiting = waiting } end
    if waits and active and active.language_known then model:set_language(active.book_id, active.language) end
end

-- One slice of reading the model files in use.
function history:wait_slice()
    local waits = self.waits_for_files
    if not waits or not self.store then return false end
    if self.shelf then with_shelf(self.shelf.slice, self.shelf) end
    self:load_model(waits.has_old_pages)
    return true
end

function history:learn(row)
    self.learning_id = row.id
    self.model:learn(row)
    self.learning_id, self.model_changed = nil, true
end

function history:pass_over(id, version)
    local panel = require("readingprofile_panel")
    self.store:set_state(panel.NAME, panel.pass_over(self.store:get_state(panel.NAME), id, version))
end

-- todo.limit: how many rows the next slice reads. It fits itself to the device.
local function set_pace(todo, took)
    if took > C.SLICE_MS / 2 then
        todo.limit = math.max(1, math.floor(todo.limit / 2))
    elseif took < C.SLICE_MS / 5 then
        todo.limit = math.min(500, todo.limit * 2)
    end
end

-- Of the open book it may not be saved yet.
function history:language_of(book)
    local is_open = active and active.book_id == book.id and active.language_known
    return is_open and active.language or book.text_language
end

-- One slice of relearning. True if there is more to do right now. First the pages
-- in the file, then those that wait to be written.
function history:relearn_slice()
    local todo = self.relearn
    if not todo or not self.store then return false end
    local began = precise_ms()
    if todo.books_after then
        local books = self.store:rows("book", todo.books_after, 50, true)
        if not books then return false end
        for _, book in ipairs(books) do
            self.model:set_language(book.id, self:language_of(book))
            todo.books_after = book.id
        end
        if #books < 50 then todo.books_after = nil end
        return true
    end
    local rows = self.store:rows("page_view", todo.after, todo.limit, true)
    if not rows then return false end
    for _, row in ipairs(rows) do
        self:learn(row)
        todo.after = row.id
    end
    if #rows < todo.limit then
        for _, row in ipairs(todo.waiting) do
            if row.id > todo.after then self:learn(row) end
        end
        self.relearn = nil
        self.model_changed = true
        return false
    end
    set_pace(todo, precise_ms() - began)
    return true
end

-- One slice of going through all saved pages. read() takes the next rows, and says true if
-- there were no more. The result: false = go on, true = every page was read, also those that
-- were waiting to be written, nil = not now: the file can't be read, or the history isn't
-- the same any more. read() says nil if the file can't be read: that is not its end.
function history:read_slice(todo, read)
    local began, generation, model = precise_ms(), self.generation, self.model
    local is_done = read()
    if is_done and self.unsaved_views > 0 then
        -- In the same go, or the next page would be turned meanwhile.
        if not self:flush() or self.generation ~= generation or self.model ~= model then return nil end
        repeat is_done = read() until is_done ~= false
    end
    if is_done == false and not todo.books_after then set_pace(todo, precise_ms() - began) end
    return is_done
end

-- What the session end has missed: at first all there is, or it was thrown away. Nobody
-- sees what it says, so the line doesn't wait for it.
function history:sittings_slice()
    local todo, model = self.sittings or { after = 0, limit = FIRST_ROWS }, self.model
    self.sittings = todo
    local is_done = self:read_slice(todo, function()
        local rows = self.store:rows("page_view", todo.after, todo.limit, true)
        if not rows then return nil end
        for _, row in ipairs(rows) do
            model:learn_sittings(row)
            todo.after = row.id
        end
        return #rows < todo.limit
    end)
    if not is_done then return is_done == false end
    model:sittings_are_learned()
    self.sittings, self.model_changed = nil, true
    return true
end

-- Trying a new model file --------------------------------------------------------------

-- Reads what a trial hasn't seen yet, for read_slice.
function history:trial_rows(todo)
    if todo.flushes ~= self.flushes then
        todo.flushes = self.flushes
        todo.books_after = todo.books_after or todo.new_books
    end
    if todo.books_after then
        local books = self.store:rows("book", todo.books_after, 50, true)
        if not books then return nil end
        for _, book in ipairs(books) do
            -- One without a language yet is read again.
            if not book.text_language then todo.new_books = math.min(todo.new_books or book.id - 1, book.id - 1) end
            book.text_language = self:language_of(book)
            todo.contest:add("book", book)
            todo.books_after = book.id
        end
        if #books == 50 then return false end
        -- Those that come later are read again, for their language is found later still.
        todo.new_books, todo.books_after = todo.new_books or todo.books_after, nil
        return false
    end
    local rows = self.store:rows("page_view", todo.after, todo.limit, true)
    if not rows then return nil end
    for _, row in ipairs(rows) do
        todo.contest:add("page_view", row)
        todo.after = row.id
    end
    return #rows < todo.limit
end

function history:trial_slice()
    local todo = self.trial
    local is_done = self:read_slice(todo, function() return self:trial_rows(todo) end)
    if not is_done then return is_done == false end
    self.trial = nil
    if self.shelf:judged(todo.file, todo.contest:result(), todo.after) then
        self.files, self.model, self.model_changed = todo.files, todo.contest.new.panel, true
        if active and active.language_known then self.model:set_language(active.book_id, active.language) end
    end
    self:put_states()
    self:save_shelf()
    self.dirty = true
    return true
end

-- What can wait for years. True if there is more to do right now.
function history:extra_slice()
    if not self.has_extras or not self.model or self:has_work() then return false end
    if self.model.needs_sittings then return self:sittings_slice() end
    if not self.shelf then
        self.has_extras = false
        return false
    end
    if self.trial then return self:trial_slice() end
    if self.shelf:slice() then return true end
    local file, is_waiting = self.shelf:candidate(self.model.upto or 0)
    if is_waiting then return true end
    if not file then
        self.has_extras = false
        self:save_shelf()
        return false
    end
    local panel = require("readingprofile_panel")
    -- The files in use, but for this one.
    local function with(params)
        local files = {}
        for name, used in pairs(self.files) do files[name] = used end
        files[file.name] = params
        return files
    end
    local files = with(file.params)
    local base = file.base and panel.contestant(with(file.base.params), C, self.model) or nil
    self.trial = { file = file, files = files, after = 0, limit = FIRST_ROWS, books_after = 0,
        contest = require("readingprofile_trial").new(panel.contestant(self.files, C, self.model),
            panel.contestant(files, C, self.model), C, base) }
    return true
end

-- The sums behind the profile --------------------------------------------------------

function history:reset_tally()
    self.tally, self.behind, self.fresh = nil, { limit = FIRST_ROWS }, {}
    self.unsaved_sums, self.has_lost_tally, self.work_at = 0, false, self.views
    self.waits_for_load = false
end

function history:add_to_tally(table_name, row)
    self.tally:add(table_name, row)
    if table_name == "page_view" then self.unsaved_sums = self.unsaved_sums + 1 end
end

-- What was put aside at the last page turns.
function history:feed()
    local fresh = self.fresh
    if self.behind or not fresh[1] then return end
    self.fresh = {}
    for _, item in ipairs(fresh) do self:add_to_tally(item[1], item[2]) end
end

-- The order readingprofile_tally asks for. Each table goes on where the tally
-- left it, but books have to be read as a whole.
local STAGES = { "book", "layout", "coverage", "toc_snapshot", "book_event", "reader_event", "page_view" }

-- The predictions made on views up to `last`: they come before the view. False if
-- they can't be read.
function history:add_predictions(todo, last)
    while true do
        local list = todo.predictions
        if not list or todo.at > #list and #list == todo.count then
            todo.count = todo.limit
            list = self.store:rows("prediction", self.tally:upto().prediction, todo.count, true)
            if not list then return false end
            todo.predictions, todo.at = list, 1
        end
        local row = list[todo.at]
        if not row or (row.page_view_id or 0) > last then return true end
        self:add_to_tally("prediction", row)
        todo.at = todo.at + 1
    end
end

-- Takes a while and can't be cut, see load_soon. True if the sums are there.
function history:load_tally()
    if self.tally or not self.behind or not self.store then return self.tally ~= nil end
    local state, err = self.store:get_state(tally.NAME)
    if err then
        report("get_state", err)
        return false
    end
    self.tally = tally.new(state, C)
    -- Not in the same go: a touch that came meanwhile is first.
    if self.askers[1] then UIManager:nextTick(self.tell_loaded) end
    return true
end

-- One slice of catching up with the file, like relearn_slice.
function history:catch_up_slice(may_load)
    local todo = self.behind
    if not todo or not self.store then return false end
    local began = precise_ms()
    if not self.tally then return may_load and self:load_tally() or false end
    -- Also when something was written in between: the other tables go before the new
    -- views again.
    if todo.flushes ~= self.flushes then
        todo.flushes, todo.predictions, todo.stage, todo.after_book = self.flushes, nil, 1, 0
    end

    local name, limit = STAGES[todo.stage], todo.limit
    local rows = self.store:rows(name, name == "book" and todo.after_book or self.tally:upto()[name], limit, true)
    if not rows then return false end
    for _, row in ipairs(rows) do
        if name == "page_view" and not self:add_predictions(todo, row.id) then return false end
        self:add_to_tally(name, row)
        if name == "book" then todo.after_book = row.id end
    end
    if #rows < limit then
        if name ~= "page_view" then
            -- Rows of another table take another time.
            todo.stage = todo.stage + 1
            -- A chapter list may be long, and is one row.
            todo.limit = STAGES[todo.stage] == "toc_snapshot" and 1 or FIRST_ROWS
            return true
        elseif not self:add_predictions(todo, math.huge) then
            return false
        else
            self.behind = nil
            self:feed()
            return false
        end
    end
    set_pace(todo, precise_ms() - began)
    return true
end

-- Reading on other devices ----------------------------------------------------------

function recorder.counts_elsewhere()
    local settings = G_reader_settings:readSetting(SETTINGS_KEY)
    return type(settings) ~= "table" or settings.elsewhere ~= false
end

-- Never the reason for a profile that can't be shown: without it, it is as it was before.
local function with_others(fn, ...)
    local ok, result = pcall(fn, ...)
    if ok then return result end
    report("other devices", result)
    -- Part of a slice may be in it already: it goes on from what was saved.
    history.others, history.others_todo, history.others_seen = nil, nil, nil
    return nil
end

local function statistics_path() return DataStorage:getSettingsDir() .. "/" .. STATISTICS_FILE end

-- Changes whenever KOReader or a sync has written something. The second answer is false
-- while more may be written without a change of it: file times are only good to 2 s.
local function statistics_mark()
    local lfs, path, mark, is_settled = require("libs/libkoreader-lfs"), statistics_path(), {}, true
    for _, ending in ipairs({ "", "-wal" }) do
        local found = lfs.attributes(path .. ending)
        mark[#mark + 1] = found and found.size .. ":" .. found.modification or "-"
        if found and os.time() - found.modification <= 3 then is_settled = false end
    end
    return mark[1] ~= "-" and table.concat(mark, " ") or nil, is_settled
end

-- Reads KOReader's file, and only reads it. each gets every row; nil if it can't be read.
local function ask_statistics(sql, values, each)
    local conn, stmt
    local ok, err = pcall(function()
        conn = require("lua-ljsqlite3/init").open(statistics_path(), "ro")
        conn:set_busy_timeout(200)
        stmt = conn:prepare(sql)
        for i, value in ipairs(values) do stmt:bind1(i, value) end
        local row = stmt:step({})
        while row do
            each(row)
            row = stmt:step(row)
        end
    end)
    if stmt then pcall(stmt.close, stmt) end
    if conn then pcall(conn.close, conn) end
    if not ok then logger.dbg("ReadingProfile: KOReader's statistics:", err) end
    return ok or nil
end

function history:load_others()
    if self.others then return true end
    local state, err = self.store:get_state(elsewhere.NAME)
    if err then return false end
    self.others = elsewhere.new(state, C, function(checksum) return self.store and self.store:mark_of(checksum) or checksum end)
    return true
end

function history:begin_others()
    if not recorder.counts_elsewhere() then return end
    local mark, is_settled = statistics_mark()
    if not mark or mark == self.others_seen or self.others_todo then return end
    -- What was read here has to be known as such: it goes to the file first.
    if self.dirty and not self:flush() or not self.store then return end
    if not self:load_others() then return end
    local first_ts, off = self.store:recorded_since()
    if not first_ts then return end
    local state, count, sum, last = self.others.state, nil, nil, nil
    if not ask_statistics("SELECT count(*), total(start_time), (SELECT max(rowid) FROM page_stat_data) "
        .. "FROM page_stat_data WHERE rowid <= ?", { state.after },
        function(row) count, sum, last = tonumber(row[1]), tonumber(row[2]), tonumber(row[3]) end) then return end
    -- Something was deleted there, or the history here is another one: all of it again.
    if count ~= state.count or sum ~= state.sum or state.first_ts ~= first_ts then
        self.others = elsewhere.new(elsewhere.empty(state.without), C, self.others.key)
        self.others.state.first_ts = first_ts
    end
    -- What is written from now on may be about pages that aren't in our file yet.
    self.others_todo = { last = last or 0, mark = is_settled and mark or nil, off = off, limit = STATISTICS_ROWS }
end

-- Whether a line of KOReader's is about something that was read, or deliberately not
-- recorded, on this device.
function history:is_from_here(event, off)
    local from, to = event.start_ts, event.start_ts + event.duration_s
    if event.start_ts < self.others.state.first_ts - CLOCKS_APART_S then return true end
    -- Deleted, but still open: see history:forget_again.
    if self.still_open == event.md5 then return true end
    for _, time_off in ipairs(off) do
        if to >= time_off[1] and from <= (time_off[2] or math.huge) then return true end
    end
    local id = self.store:find_book(event.md5)
    if not id then return false end
    -- The page on screen isn't in the file yet.
    local open = active and active.pv and active.book_id == id and active.pv.view.row or nil
    local was_open, err = self.store:was_open(id, event, CLOCKS_APART_S, open)
    if err then error(err, 0) end
    return was_open
end

-- A book that was deleted while it was open: nothing of it is recorded until it is opened
-- again, but KOReader goes on counting. That isn't reading on another device.
function history:forget_again(checksum)
    if self.still_open ~= checksum then return end
    self.still_open = nil
    if not self:get(true) or not self:load_others() then return end
    self.others:forget(checksum, (recorder.wall()))
    self.store:set_state(elsewhere.NAME, self.others.state)
    self.dirty = true
    self:flush()
end

function history:others_slice()
    local todo = self.others_todo
    if not todo or not self.store then return false end
    local began, state, list, last = precise_ms(), self.others.state, {}, nil
    local seen, sum = 0, 0
    local ok = ask_statistics([[
        SELECT p.rowid, b.md5, b.title, p.page, p.start_time, p.duration, p.total_pages
        FROM page_stat_data p LEFT JOIN book b ON b.id = p.id_book
        WHERE p.rowid > ? AND p.rowid <= ? ORDER BY p.rowid LIMIT ?]], { state.after, todo.last, todo.limit }, function(row)
        seen, last = seen + 1, tonumber(row[1])
        local md5_, start_ts, duration_s = row[2], tonumber(row[5]), tonumber(row[6])
        sum = sum + (start_ts or 0)
        if type(md5_) == "string" and start_ts and duration_s then
            list[#list + 1] = { md5 = md5_, title = row[3], page = tonumber(row[4]), pages = tonumber(row[7]),
                start_ts = start_ts, duration_s = duration_s }
        end
    end)
    if not ok then
        self.others_todo = nil
        return false
    end
    for _, event in ipairs(list) do
        if not self:is_from_here(event, todo.off) then self.others:add(event) end
    end
    if seen > 0 then state.after, state.count, state.sum, todo.has_new = last, state.count + seen, state.sum + sum, true end
    if seen < todo.limit then
        self.others:tidy()
        if todo.has_new then self.store:set_state(elsewhere.NAME, state) end
        self.others_seen, self.others_todo, self.dirty = todo.mark, nil, self.dirty or todo.has_new
        return false
    end
    set_pace(todo, precise_ms() - began)
    return true
end

-- Minutes from UTC here at another time: not the same in summer and winter.
function recorder.offset_at(ts)
    local utc = os.date("!*t", ts)
    utc.isdst = os.date("*t", ts).isdst
    return math.floor(os.difftime(math.floor(ts), os.time(utc)) / 60 + 0.5)
end

-- The snapshot together with what was read elsewhere; the same one if there is nothing.
function history:with_elsewhere(snap)
    if not recorder.counts_elsewhere() or not self.store or not self:load_others() then return snap end
    return with_others(elsewhere.blend, snap, self.others.state, { C = C, offset = recorder.offset_at,
        find = function(checksum) return self.store:find_book(checksum) end }) or snap
end

-- One slice of what there is to do. True if there is more to do right now.
-- may_load: also the one step that can't be cut.
function history:work(may_load)
    return with_model(self.wait_slice, self) or with_model(self.relearn_slice, self) or with_tally(self.catch_up_slice, self, may_load)
        or with_others(self.others_slice, self) or false
end

function history:has_work()
    return self.waits_for_files ~= nil or self.relearn ~= nil or self.behind ~= nil
end

local relearn_soon

-- Finite work, a slice at a time, with room for input in between.
local function relearn_step()
    if history.off or not active and not history.is_wanted or active and active.asleep_at then return end
    -- Without a book nobody tells us about sleep. It goes on when a book is opened
    -- or someone asks again.
    if not active and Device.screen_saver_mode then return end
    if history:work(not active or history.is_wanted) then
        relearn_soon()
    else
        history.is_wanted = false
        if active and with_shelf(history.extra_slice, history) then relearn_soon() end
    end
end

-- Reads the saved sums when nobody has touched the device for a moment. Without a
-- book only if someone asked, and then the next touch after a sleep tries again.
local load_step
load_step = function()
    if history.off or Device.screen_saver_mode or active and active.asleep_at then return end
    if not active and not history.askers[1] then return end
    if not history.store then
        if not history:has_file() or not history:get() then return end
        -- That took a while: the rest in a go of its own.
        UIManager:scheduleIn(0.1, load_step)
        return
    end
    with_tally(history.load_tally, history)
    -- Catching up was due already.
    if history.waits_for_load then
        history.waits_for_load = false
        relearn_soon()
    end
end

local function load_soon()
    UIManager:unschedule(load_step)
    if not history.tally and (active and history.behind or history.askers[1]) then
        UIManager:scheduleIn(LOAD_AFTER_S, load_step)
    end
end

-- The recorder of a book hears every touch. Without one this does, while someone waits.
local is_listening = false
local function listen()
    local is_needed = history.askers[1] ~= nil
    if is_needed == is_listening then return end
    is_listening = is_needed
    if is_needed then
        UIManager.event_hook:register("InputEvent", load_soon)
    else
        UIManager.event_hook:unregister("InputEvent", load_soon)
        if not active then UIManager:unschedule(load_step) end
    end
end

-- ui: only those who asked while that book was open.
function history:drop_askers(ui)
    local left = {}
    for _, asker in ipairs(self.askers) do
        if ui and asker.ui ~= ui then left[#left + 1] = asker end
    end
    self.askers = left
    listen()
end

relearn_soon = function()
    UIManager:unschedule(relearn_step)
    UIManager:scheduleIn(0.1, relearn_step)
end

-- The recorder of one document --------------------------------------------------------

--[[
    pv           the open page view (readingprofile_pageview), nil if not recording
    view         what only we need to know about it:
                 id, layout_id, end_xp, patch (columns for the finished row), counted,
                 follows ({ end_xp } of the view before, if we scrolled on from it)
    place        { page, pos, start_xp }: where the open view is
    seen         in scroll mode: what is on the screen and what of it is new
                 (readingprofile_scroll). Its end_xp: where the text ends that was counted
    signature    what the layout depends on; another one means laid out again
    windows      [widget] = { kind, ts, t0, slept0, page_view_id }: open windows
    known        surroundings as last written
    lock         the window of another plugin that took the screensaver's place
    covered_since  the last input, or the opening of the window, while one is on top
    was_away     the page was covered for so long that the sitting is over
    sitting_base awake time of the open view that belongs to the sitting before
    in_suspend   between KOReader's Suspend and Resume
    listener     what shows something (readingprofile_display), if anything does
    has_scrolled the document was scrolled, and may not have come to rest yet
    is_painting  the book is being drawn right now
    slept        seconds asleep so far; asleep_at: since when, while asleep
    hint         { cause, t }: why the next sleep or wake probably happens
]]
local Recorder = {}
Recorder.__index = Recorder

function recorder.new(ui)
    turn_on()
    local self = setmetatable({ ui = ui, doc = ui.document, windows = {}, marks = setmetatable({},
        { __mode = "k" }), known = {}, slept = 0, last_look = 0 }, Recorder)
    self.is_rolling = ui.rolling ~= nil
    history.open_ui = ui

    -- One function each, so that KOReader can find it again to remove it.
    self.on_input_done = function() protect("input", self.input_done, self) end
    self.on_painted = function() self:painted() end
    self.on_asleep = function() protect("flush", self.flush_asleep, self) end
    self.on_scrolled = function() protect("PageUpdate", self.settle_scroll, self) end
    self.on_toc = function() protect("toc", self.toc_slice, self) end
    self.on_language = function() protect("count_page", self.sample_language, self) end
    self.on_ready = function()
        -- Set only while a reload is going on.
        self.entered_by = ui.reloading and "rerender" or "open"
        UIManager:tickAfterNext(self.on_painted)
    end
    if ui.registerPostReaderReadyCallback then
        ui:registerPostReaderReadyCallback(self.on_ready)
    else
        self.start_on_ready = true
    end
    return self
end

function Recorder:onReaderReady()
    if self.start_on_ready then self.on_ready() end
end

-- After a paint: the only place for work that takes time.
function Recorder:painted()
    self.paint_pending = false
    if self.closed or self.unusable or not recorder.is_on() then return end
    if not self.pv then
        protect("open", self.open, self)
        -- The first page is counted in a go of its own.
        if self.pv then self:after_paint() else self:tell("unopened") end
        return
    end
    if not self.view.counted then
        protect("chapter", self.note_chapter, self)
        protect("count_page", self.count_page, self)
        -- The rest in the next go.
        if not self.view.counted then return end
    end
    protect("surroundings", self.look_around, self)
    if self.just_woken then
        self.just_woken = false
        self:look_at_device()
    end
    self:tell("painted")
    with_tally(history.feed, history)
    load_soon()
    -- Someone who is flipping pages would feel the wait. But not for ever.
    local is_flipping = (history.last_view_s or 0) < FLIP_S
        and history.unsaved_views < 2 * C.FLUSH_EVERY_VIEWS
    -- Old pages are only read while none is waiting to be written, so after a flush.
    -- If there is always a sleep before the next one is due, this makes one.
    -- Without the model there is no chapter line, so that doesn't wait. Its files are
    -- read without a flush: they have nothing to do with the rows.
    if history.waits_for_files then relearn_soon() end
    local relearn = history.relearn
    local is_work_due = relearn and not relearn.has_begun
        or (history:has_work() or history.has_extras) and history.views - history.work_at >= 2 * C.FLUSH_EVERY_VIEWS and not is_flipping
    if history.unsaved_views >= C.FLUSH_EVERY_VIEWS and not is_flipping or is_work_due then
        -- Old pages are read right after it, and only when nothing waits.
        protect("flush", history.flush, history, false, false, not (history:has_work() or history.has_extras))
        if history:has_work() or history.has_extras then
            if history.relearn then history.relearn.has_begun = true end
            history.work_at = history.views
            history.waits_for_load = history.behind ~= nil and not history.tally
            relearn_soon()
        end
    end
end

-- A task put off twice runs after the page is on screen, and always before the
-- next input is handled.
function Recorder:after_paint()
    if self.paint_pending then return end
    self.paint_pending = true
    UIManager:tickAfterNext(self.on_painted)
end

-- Starting on a book -----------------------------------------------------------------

function Recorder:open()
    -- Before the database: opening it takes a while, and the page is there already.
    local t = recorder.boot()
    local ts, offset = recorder.wall()
    self.checksum = self.checksum or self:find_checksum()
    if not self.checksum then
        self.unusable = true
        return report("checksum")
    end
    if not history:get() then return end
    if active and active ~= self then active:finish("close") end
    active = self

    self.known, self.windows = {}, {}
    self.asleep_at, self.lock, self.in_suspend = nil, nil, false
    self.covered_since, self.was_away, self.sitting_base = nil, false, nil
    self.signature = self:layout_signature()
    self.place = self:where()
    self.seen = nil
    self.seen = self:start_seen()
    if not self:attach() then return end
    history:check_clock(recorder.boot())
    self:book_event("open")
    if history.left_at and t - history.left_at > C.SITTING_GAP_S then history.sitting_s = 0 end

    local pv = pageview.new(C)
    local page = self:describe(self.place, self.entered_by or "open")
    page.start_ts, page.utc_offset_min = ts, offset
    pv:open(page, t)
    self.last_look = t
    self:hook()
    self.pv = pv
    self:look_around(true)
    -- KOReader may have a message on screen already.
    self:look_at_windows()
end

-- Ids are only good for the store that gave them. This gets new ones for the
-- book, the layout and the open view, also after the file had to be reopened.
function Recorder:attach()
    local s = history.store
    self.generation = history.generation
    self.view = self.view or { patch = {} }
    self.view.id = s:new_id("page_view")
    self:add_book(s)
    if not self.book_id then return false end
    self.layout_id = self:note_layout(s)
    self.view.layout_id = self.layout_id
    for _, window in pairs(self.windows) do window.page_view_id = self.view.id end
    protect("toc", self.add_toc, self)
    UIManager:unschedule(self.on_toc)
    UIManager:scheduleIn(TOC_BREAK_S, self.on_toc)
    if not history.model_loaded then
        with_model(history.load_model, history, self.view.id > 1)
    end
    if self.language_known then self:tell_model_language() end
    return true
end

local function setting(value)
    if value == "" then return nil end
    return value
end

-- Books are told apart by it. An older KOReader may not have it saved yet.
function Recorder:find_checksum()
    local saved = self.ui.doc_settings:readSetting("partial_md5_checksum")
    if saved then return saved end
    local ok, sum = pcall(function() return require("util").partialMD5(self.doc.file) end)
    return ok and sum or nil
end

function Recorder:add_book(s)
    local ui, props = self.ui, self.ui.doc_props or {}
    local settings = ui.doc_settings
    local checksum = self.checksum
    local dom_version = self.is_rolling and settings:readSetting("cre_dom_version") or nil
    local file = self.doc.file
    local attributes = require("libs/libkoreader-lfs").attributes(file) or {}

    local ts, offset = recorder.wall()
    local columns = {
        title = setting(props.display_title or props.title), authors = setting(props.authors),
        series = setting(props.series), series_index = tonumber(props.series_index),
        keywords = setting(props.keywords), language = setting(props.language),
        format = (file:match("%.([^./]+)$") or ""):lower(), cre_dom_version = dom_version,
        file_mtime = attributes.modification, file_size = attributes.size, rating = self:rating() or false,
        first_seen_xp = self.place.start_xp, first_seen_progress = self:progress(self.place),
        first_seen_ts = ts, first_seen_utc_offset_min = offset,
    }
    self.book_id = s:book(checksum, columns)
    if self.book_id then history:book_changed(self.book_id, columns) end
    local old_version = history.dom_versions[checksum]
    if old_version and dom_version and old_version ~= dom_version then
        self:book_event("dom_version", dom_version)
    end
    history.dom_versions[checksum] = dom_version
    self:note_status()
end

function Recorder:summary()
    return self.ui.doc_settings:readSetting("summary") or {}
end

function Recorder:rating()
    local rating = tonumber(self:summary().rating)
    return rating and rating > 0 and rating or nil
end

function Recorder:book_event(kind, value)
    local ts, offset = recorder.wall()
    history:add("book_event", { book_id = self.book_id, ts = ts, utc_offset_min = offset, kind = kind,
        value = value })
end

function Recorder:note_status()
    local status = self:summary().status
    if status and status ~= history.store:last_book_event(self.book_id, "status") then
        self:book_event("status", status)
    end
end

function Recorder:add_toc()
    local toc = self.ui.toc
    if not toc then return end
    if toc.fillToc then toc:fillToc() end
    local ignored = {}
    for depth, is_ignored in pairs(toc.toc_ticks_ignored_levels or {}) do
        if is_ignored then ignored[#ignored + 1] = depth end
    end
    table.sort(ignored)
    local ts, offset = recorder.wall()
    self.toc_job = { list = toc.toc or {}, ignored = ignored, ts = ts, offset = offset, items = {}, lines = {},
        sum = md5()(table.concat(ignored, ",")) }
    self.toc_changed = false
end

-- Most lists are known: that is told by a sum. A new one is made ready for the file. A
-- list may have hundreds of chapters, so both go bit by bit. at_once: all of it now.
function Recorder:toc_slice(at_once)
    local job = self.toc_job
    if not job then return end
    local began = precise_ms()
    local function is_time_up() return not at_once and precise_ms() - began > C.SLICE_MS / 2 end
    local function later() UIManager:scheduleIn(TOC_BREAK_S, self.on_toc) end
    while not job.hash do
        local i = #job.items + 1
        local item = job.list[i]
        if item then
            job.items[i] = { depth = item.depth, title = item.title, xp = item.xpointer, page = item.page }
            job.sum("\30" .. table.concat({ tostring(item.depth), tostring(item.title),
                tostring(item.xpointer or item.page) }, "\31"))
        else
            job.hash = job.sum()
        end
        if is_time_up() then return later() end
    end
    if history.store:toc_hash(self.book_id) ~= job.hash then
        while job.items[#job.lines + 1] do
            job.lines[#job.lines + 1] = jsonl.encode(job.items[#job.lines + 1]) or "{}"
            if is_time_up() then return later() end
        end
        local id = history.store:toc(self.book_id, { ts = job.ts, utc_offset_min = job.offset, toc_hash = job.hash,
            ignored_levels = job.ignored, items_json = job.lines[1] and jsonl.joined(job.lines) or {} })
        history.dirty = true
        if id then
            history:put_aside("toc_snapshot", { book_id = self.book_id, ts = job.ts, items_json = job.items }, id)
        end
    end
    self.toc_job = nil
end

-- The id of the present layout. The tally wants to know the size of the letters.
function Recorder:note_layout(store)
    local props = self:layout_props()
    local id = store:layout(props)
    if id then history:put_aside("layout", { font_size = props.font_size }, id) end
    return id
end

function Recorder:layout_props()
    local ui, screen = self.ui, Device.screen
    local set = self.doc.configurable or {}
    local props = {
        view_mode = self:is_scrolling() and "scroll" or "page", visible_pages = 1,
        rotation = screen:getRotationMode(), screen_w = screen:getWidth(), screen_h = screen:getHeight(),
        dpi = screen:getDPI(), device_model = Device.model,
    }
    if not self.is_rolling then return props end

    local sides = set.h_page_margins or {}
    local ok, dictionary = pcall(function()
        return require("libs/libkoreader-cre").getSelectedHyphDict()
    end)
    props.visible_pages = self.doc:getVisiblePageCount()
    props.font_face = ui.font and ui.font.font_face
    props.font_size = set.font_size
    props.font_weight = set.font_base_weight
    props.word_spacing = type(set.word_spacing) == "table" and table.concat(set.word_spacing, ",") or nil
    props.hyphenation = ok and (dictionary == "@none" and "off" or dictionary) or nil
    props.embedded_styles = (set.embedded_css == 1 or set.embedded_css == true) and 1 or 0
    props.line_spacing = set.line_spacing
    if sides[1] and sides[2] and set.t_page_margin and set.b_page_margin then
        props.margins = table.concat({ sides[1], set.t_page_margin, sides[2], set.b_page_margin }, ",")
    end
    return props
end

-- Where we are ---------------------------------------------------------------------

function Recorder:is_scrolling()
    return scroll.is_on(self.ui)
end

-- What a view that begins now adds to what was seen. nil in page mode.
function Recorder:start_seen(entered_by, screen, was_read)
    screen = screen or self:is_scrolling() and scroll.screen(self.ui) or nil
    if not screen then return nil end
    local old = self.seen
    local seen = scroll.start(old, screen, entered_by, was_read)
    -- In an e-book. The end of what is new is found when it is counted.
    seen.end_xp = old and seen.bottom == old.bottom and old.end_xp or nil
    return seen
end

-- Cheap: compared on every page event. The rendering hash of the text engine
-- covers fonts, margins, styles and the number of columns.
function Recorder:layout_signature()
    local screen, rolling = Device.screen, self.ui.rolling
    -- Not the rotation: upside down the page is the same.
    local parts = { screen:getWidth(), screen:getHeight(), tostring(self:is_scrolling()) }
    if rolling then
        parts[4] = tostring(rolling.rendering_hash)
        parts[5] = tostring(rolling.nb_partial_rerenderings)
        parts[6] = tostring(rolling.hide_nonlinear_flows)
        parts[7] = self.doc:getVisiblePageCount()
    end
    return table.concat(parts, " ")
end

function Recorder:where(page, pos)
    local doc = self.doc
    if not self.is_rolling then
        -- In scroll mode KOReader's page is the last one in view.
        local first = self:is_scrolling() and (self.ui.view.page_states or {})[1]
        return { page = first and first.page or page or (self.ui.paging and self.ui.paging.current_page) or 1 }
    end
    page = page or doc:getCurrentPage()
    if self:is_scrolling() then
        return { page = page, pos = pos or doc:getCurrentPos(), start_xp = doc:getXPointer() }
    end
    return { page = page, start_xp = doc:getPageXPointer(page) }
end

function Recorder:progress(place)
    if place.pos then
        local height = self.doc.info.doc_height
        return height and height > 0 and math.min(1, place.pos / height) or nil
    end
    local count = self.doc:getPageCount()
    local above = self.seen and self.seen.screen.top or place.page - 1
    return count and count > 0 and above / count or nil
end

function Recorder:end_of_page(place)
    if not self.is_rolling or place.pos then return nil end
    local after = place.page + self.doc:getVisiblePageNumberCount()
    return after <= self.doc:getPageCount() and self.doc:getPageXPointer(after) or nil
end

-- The `page` argument of pageview.
function Recorder:describe(place, entered_by)
    local ts, offset = recorder.wall()
    self.view = { id = self.view and not self.pv and self.view.id or history.store:new_id("page_view"),
        layout_id = self.layout_id, patch = {}, end_xp = self:end_of_page(place) }
    return { id = self.view.id, book_id = self.book_id, layout_id = self.layout_id, start_ts = ts,
        utc_offset_min = offset, page = place.page, page_count = self.doc:getPageCount(),
        start_xp = place.start_xp, end_xp = self.view.end_xp, progress = self:progress(place),
        page_share = self.seen and self.seen.share, feature_version = textstats.FEATURE_VERSION,
        entered_by = entered_by }
end

-- The page a turn leads to, as ReaderRolling and ReaderPaging work it out:
-- hidden parts are skipped, and two pages in view are turned together.
function Recorder:neighbour(page, forward)
    local doc = self.doc
    local steps = self.is_rolling and doc:getVisiblePageNumberCount() or 1
    for _ = 1, steps do
        local next_page = forward and doc:getNextPage(page) or not forward and doc:getPrevPage(page)
        if not next_page or next_page <= 0 then break end
        page = next_page
    end
    return page
end

-- How the reader got to this place; nil if it is where they were already.
function Recorder:move_to(place)
    local old = self.place
    if place.page == old.page then return nil end
    if place.page == self:neighbour(old.page, true) then return "forward" end
    if place.page == self:neighbour(old.page, false) then return "back" end
    return "jump"
end

-- Turning pages --------------------------------------------------------------------------

function Recorder:onPageUpdate(page)
    if not self:is_scrolling() then return self:arrive(page) end
    if not self.is_rolling then self:scrolled() end
end

-- While KOReader fills the screen of a scrolled PDF it names every page it looks
-- at, one after the other and back again. Only where it ends counts, and that is
-- known when it is done. With a touch, input_done sees to it.
function Recorder:scrolled()
    if self.has_scrolled then return end
    self.has_scrolled = true
    if not self.input_pending then UIManager:nextTick(self.on_scrolled) end
end

-- While a finger moves the page, or it glides on by itself, nobody reads. And a pan that
-- turns out to be a swipe is taken back. KOReader draws the page once more when it rests.
function Recorder:settle_scroll()
    if not self.has_scrolled or UIManager.currently_scrolling then return end
    self.has_scrolled = false
    if not self:is_scrolling() then return end
    if self.is_rolling then return self:arrive(self.doc:getCurrentPage(), self.doc:getCurrentPos()) end
    self:arrive(self.ui.paging.current_page)
end

function Recorder:onPosUpdate(pos, page)
    if not self:is_scrolling() then return end
    if UIManager.currently_scrolling then return self:scrolled() end
    self:arrive(page, pos)
end

-- Still the same view, but time has gone by, and KOReader is about to draw.
function Recorder:glide(screen)
    if not scroll.glide(self.seen, screen) then return end
    self:tell("scrolled")
    self:after_paint()
end

function Recorder:arrive(page, pos)
    if not self.pv then return self:after_paint() end
    local signature = self:layout_signature()
    local screen = self:is_scrolling() and scroll.screen(self.ui) or nil
    local entered_by
    if signature ~= self.signature then
        entered_by = "rerender"
    elseif screen and self.seen then
        entered_by = scroll.moved(self.seen, screen)
        if not entered_by then return self:glide(screen) end
    else
        entered_by = self:move_to({ page = page, pos = pos })
        if not entered_by then return end
    end

    local t = recorder.boot()
    local place = self:where(page, pos)
    if entered_by == "rerender" then
        self.signature = signature
        self.pv:layout_changed(t)
        self.layout_id = history.store and self:note_layout(history.store) or self.layout_id
    end
    if not history.store then
        -- Lost and not back yet: this view can't be kept.
        self:tell("failed")
        self.pv = nil
        return self:after_paint()
    end
    history:check_clock(t)
    self:write_light()
    local old_view = self.view
    local elapsed = self.pv:elapsed(t)
    local counted_to = self.seen and self.seen.end_xp
    self.seen = self:start_seen(entered_by, screen, elapsed ~= nil and elapsed.awake_s >= FLIP_S)
    local page_facts = self:describe(place, entered_by)
    self.view.follows = place.pos and entered_by == "forward" and { end_xp = counted_to } or nil
    local row = self.pv:turn(page_facts, t, self:turn_method(entered_by))
    self.place = place
    self:keep(row, old_view, elapsed, t)
    -- KOReader's own time is for whole pages.
    self:tell("turned", entered_by, not self.seen and place.page or nil)
    self:after_paint()
end

-- Awake time in this sitting. elapsed: from pv:elapsed.
function Recorder:sitting(elapsed)
    return math.max(0, elapsed.awake_s - (self.sitting_base or 0))
        + (elapsed.since_wake and 0 or history.sitting_s)
end

-- A window left open for long without a touch, such as a clock at night, ends
-- the sitting. Called with every input and whenever the windows are looked at.
function Recorder:note_absence(t)
    if self.covered_since and t - self.covered_since > C.SITTING_GAP_S then self.was_away = true end
end

-- The page is in view again.
function Recorder:page_is_back(t)
    self:note_absence(t)
    self.covered_since = nil
    if not self.was_away then return end
    self.was_away = false
    history.sitting_s, self.sitting_base = 0, self.pv:elapsed(t).awake_s
end

-- Files a finished page view.
function Recorder:keep(row, view, elapsed, t)
    if elapsed then
        self:note_absence(t)
        -- Left while still covered: the page never came back.
        history.sitting_s = self.was_away and 0 or self:sitting(elapsed)
        self.sitting_base = nil
    end
    history.left_at = t
    if not row or not history.store then return end
    history.last_view_s = row.total_s
    -- The store may have been opened again since the view began.
    row.id, row.book_id, row.layout_id = view.id, self.book_id, view.layout_id
    for column, value in pairs(view.patch) do row[column] = value end
    if history.model and not history.relearn then
        local began = precise_ms()
        with_model(history.learn, history, row)
        history:sample("model_update", precise_ms() - began)
    end
    local later = history.waits_for_files or history.relearn
    if later then table.insert(later.waiting, row) end
    history:add("page_view", row)
    history.views = history.views + 1
    history.unsaved_views = history.unsaved_views + 1
    history.perf_views = history.perf_views + 1
end

-- KOReader doesn't say how a page was turned. A gesture handled just now did it;
-- a key is what is left if the device has keys and nothing else fits.
function Recorder:turn_method(entered_by)
    if entered_by == "rerender" or not self.in_input or problems.parts_off.Gesture then return nil end
    if self.gesture then return self.gesture end
    if entered_by == "jump" or self.was_covered or self.other_gesture then return nil end
    return Device:hasKeys() and "key" or nil
end

local GESTURES = { tap = "tap", double_tap = "tap", swipe = "swipe", multiswipe = "swipe", pan = "swipe" }

function Recorder:onGesture(ges)
    if not self.in_input or type(ges) ~= "table" then return end
    self.gesture = GESTURES[ges.ges]
    self.other_gesture = not self.gesture
end

function Recorder:onDocumentRerendered()
    -- Usually the page event before this one has told us already.
    if self.pv then self:arrive(self.doc:getCurrentPage(), self.is_rolling and self:is_scrolling()
        and self.doc:getCurrentPos() or nil) end
end

function Recorder:onDocumentPartiallyRerendered()
    if self.pv then self.pv:layout_changed(recorder.boot()) end
end

-- A PDF that is turned on its side says nothing else.
function Recorder:onSetDimensions()
    if self.pv and not self.is_rolling then self:arrive(self.ui.paging.current_page) end
end

function Recorder:onTocReset()
    self.toc_changed = true
end

function Recorder:onEndOfBook()
    if self.pv then self:book_event("end_reached") end
end

-- Counting the text ----------------------------------------------------------------------

-- Scroll mode in an e-book: the text that wasn't on screen before, so that each piece is
-- counted once. nil if that can't be told. Also finds where the view ends.
function Recorder:new_text_in_view()
    local doc, view = self.doc, self.view
    -- The lines in view; no highlight is drawn.
    local range = doc._document:getTextFromPositions(0, 0, self.ui.dimen.w, self.ui.dimen.h, false, false)
    if not range then return "" end
    view.end_xp, view.patch.end_xp = range.pos1, range.pos1
    local seen = self.seen
    if seen and seen.bottom == seen.screen.bottom then seen.end_xp = seen.end_xp or range.pos1 end
    if not view.follows then return range.text or "" end
    if seen and seen.share == 0 then return nil end
    -- The view before went by too fast to be looked at.
    if not view.follows.end_xp then return nil end
    -- 1: the second place is after the first one.
    local to_end = doc:compareXPointers(view.follows.end_xp, range.pos1)
    if not to_end then return nil end
    if to_end < 1 then return "" end
    return require("document/credocument").getTextFromXPointers(doc, view.follows.end_xp, range.pos1) or ""
end

-- Goes around KOReader's cache, which keeps the drawn pages as well: the text of
-- a whole chapter could push them out, and drawing one again takes seconds.
local function uncached_lines(doc, page)
    local opened = doc._document:openPage(page)
    local ok, lines = pcall(opened.getPageText, opened)
    opened:close()
    if not ok then error(lines, 0) end
    return lines
end

-- PDF and DjVu have it, pictures don't. is_ahead: not the page on screen. from, to: only
-- this part of the page, from 0 to 1. Its words are taken in their order: where they stand
-- can't be told if the page is laid out anew or turned, and of the whole page none is lost
-- and none comes twice. Second result: whether there is text on the page at all.
function Recorder:pdf_text(page, is_ahead, from, to)
    local doc = self.doc
    -- A comic is a pile of pictures. Asking would read each of them from the file.
    if tostring(doc.file):lower():find("%.cb[7rtz]$") then return "" end
    -- Broken text in a DjVu, and scanned ones are full of it, makes KOReader fail with the next
    -- page it draws. So they are read as what they are, pictures.
    if doc.provider == "djvulibre" or self.is_pictures then return "" end
    local lines
    if is_ahead and doc.provider == "mupdf" then
        lines = uncached_lines(doc, page)
    else
        lines = doc.getPageTextBoxes and doc:getPageTextBoxes(page)
    end
    -- Asked, and there is none: a scan or a comic. Else nobody can tell.
    if type(lines) ~= "table" then return doc.getPageTextBoxes and "" or nil end
    local parts = {}
    -- Lines of words. A line break doesn't end a sentence here.
    for _, line in ipairs(lines) do
        for _, word in ipairs(line) do
            if type(word.word) == "string" then parts[#parts + 1] = word.word end
        end
    end
    if not from then return table.concat(parts, " ") end
    local first, last = math.floor(from * #parts + 0.5) + 1, math.floor(to * #parts + 0.5)
    return table.concat(parts, " ", first, last), #parts > 0
end

-- Before anything is counted in a PDF: whether its pages are pictures, by a few places in the
-- middle, for one slice of time. They are the same each time it is opened, and so is the
-- answer. True: not known yet.
function Recorder:is_undecided()
    if self.is_pictures ~= nil or self.is_rolling then return false end
    local votes = self.word_votes or { asked = 0, few = 0, slow_blanks = 0 }
    self.word_votes = votes
    local count, half, began, now_asked = self.doc:getPageCount(), #WORD_PLACES / 2, precise_ms(), 0
    repeat
        votes.asked, now_asked = votes.asked + 1, now_asked + 1
        local page = math.max(1, math.floor(count * WORD_PLACES[votes.asked]))
        local asked_at = precise_ms()
        -- A page that can't be read has none.
        local ok, text = pcall(self.pdf_text, self, page, true)
        local stats = ok and text and text ~= "" and textstats.count(text)
        -- Two letters of Japanese or Thai say about as much as a word.
        if not ok or text == "" or stats and stats.words + stats.cjk_chars / 2 < FEW_WORDS then votes.few = votes.few + 1 end
        if text == "" and precise_ms() - asked_at > C.COUNT_BUDGET_MS then votes.slow_blanks = votes.slow_blanks + 1 end
        local is_scan = votes.slow_blanks == SLOW_BLANKS and votes.few == votes.asked
        if is_scan or votes.few > half or votes.asked - votes.few > half then
            self.is_pictures, self.word_votes = is_scan or votes.few > half, nil
            return false
        end
        -- Another one like these has to fit.
    until (precise_ms() - began) * (1 + 1 / now_asked) > C.SLICE_MS
    return true
end

-- Scroll mode in a PDF: the words of what wasn't on screen before. nil if nothing can be
-- learned from this view: nothing is new, only a margin is, or there is both a page of text
-- and a picture, and nobody knows which of them took the time.
function Recorder:new_words()
    local seen, texts = self.seen, {}
    if not seen or seen.share == 0 then return nil end
    local with_text = 0
    for _, part in ipairs(scroll.pages(seen.from, seen.bottom)) do
        local text, has_text = self:pdf_text(part.page, false, part.from, part.to)
        if not text then return nil end
        if has_text then
            with_text = with_text + (part.to - part.from) / seen.share
            texts[#texts + 1] = text
        end
    end
    if with_text <= MIXED then return "" end
    local all = table.concat(texts, " ")
    return with_text >= 1 - MIXED and all:find("%S") and all or nil
end

-- The text to count, without touching what KOReader has drawn. nil if
-- this view can't be counted.
function Recorder:page_text()
    local doc = self.doc
    if not self.is_rolling then
        if self:is_scrolling() then return self:new_words() end
        return self:pdf_text(self.place.page)
    end
    if self:is_scrolling() then return self:new_text_in_view() end
    if not self.place.start_xp then return "" end
    if not self.view.end_xp then
        -- The last page: up to the end of what is on it.
        local range = doc._document:getTextFromPositions(0, 0, self.ui.dimen.w, self.ui.dimen.h,
            false, false)
        return range and range.text or ""
    end
    -- The method of the class: the one of the document would also throw away the
    -- drawn page, and the next repaint would have to draw it again.
    return require("document/credocument").getTextFromXPointers(doc, self.place.start_xp,
        self.view.end_xp) or ""
end

-- Counting can't be interrupted, so what is over the budget is the usual cost of
-- this book's last pages. Then only every tenth page is tried.
function Recorder:is_too_slow()
    local costs = self.costs or {}
    self.costs = costs
    if #costs < 5 or median_of(costs) <= C.COUNT_BUDGET_MS then return false end
    self.not_counted = (self.not_counted or 0) + 1
    return self.not_counted % 10 ~= 0
end

-- 0: the chapter ends in view. After the page is drawn, because KOReader may still
-- have the old list of chapters when a page of a new layout is announced.
function Recorder:note_chapter()
    local doc, toc, page = self.doc, self.ui.toc, self.place.page
    if not self.is_rolling or not toc or self:is_scrolling() then return end
    if doc:getVisiblePageNumberCount() > 1 then
        local right = page + 1
        if right <= doc:getPageCount() and doc:getPageFlow(right) == doc:getPageFlow(page)
                and toc:getNextChapter(right) == toc:getNextChapter(page) then
            page = right
        end
    end
    -- A title page or a preface ends no chapter.
    if backmatter.here(self.ui, page) ~= "chapter" then return end
    self.view.patch.chapter_pages_left = toc:getChapterPagesLeft(page, true)
end

function Recorder:count_page()
    if self:is_undecided() then
        -- A moment for the reader's next touch.
        self.paint_pending = true
        return UIManager:scheduleIn(WORD_REST_S, self.on_painted)
    end
    self.view.counted = true
    local late = {}
    if self.is_rolling then
        late.images = self.doc.getDrawnImagesStatistics and self.doc:getDrawnImagesStatistics() or nil
        local pagemap = self.ui.pagemap
        if pagemap and pagemap.has_pagemap then late.page_label = pagemap:getFirstPageLabel(true) end
    end
    self.pv:update(late)
    local began = precise_ms()
    local text
    if self.is_rolling and self:is_scrolling() then
        -- Always: the next view has to know where this one ends.
        text = self:page_text()
        if not text then return end
    end
    if self:is_too_slow() then return end
    text = text or self:page_text()
    if not text then return end
    local stats = textstats.count(text, self.language)
    local took = precise_ms() - began
    if not self.language_known and classify.units(stats) > 0 then
        self:find_language(text)
        if self.language then stats = textstats.count(text, self.language) end
    end
    if self.language and recorder.load_common_words(self.language) then
        -- The list of words takes some goes. Then the page is counted with it.
        self.view.counted = false
        return self:after_paint()
    end
    if self.samples and self.samples.view_id == self.view.id then self.samples.is_counted = true end
    self.pv:update({ stats = stats })
    history:sample("count_page", took)
    table.insert(self.costs, took)
    if #self.costs > 5 then table.remove(self.costs, 1) end
    if not self.seen and (not self.is_rolling or self.doc:getVisiblePageNumberCount() == 1) then
        self:tell("counted", self.place.page, classify.units(stats))
    end
end

-- What this page says holds for a moment only: a book may begin with pages in another
-- language than its own. So a few pages from its middle are asked in the next moments of
-- rest, unless it was asked before and this page agrees.
function Recorder:find_language(text)
    self.language_known = true
    local saved, here = history.languages[self.checksum], language.of((self.ui.doc_props or {}).language, text)
    self.language = saved or here
    self.language_is_sure = saved ~= nil and saved == here
    self.samples = { text, view_id = self.view.id }
    self:tell_model_language()
    if not self.language_is_sure then UIManager:scheduleIn(SAMPLE_REST_S, self.on_language) end
end

-- One page at a time. The last one decides.
function Recorder:sample_language()
    local samples = self.samples
    if not self.pv or not samples then return end
    local count = self.doc:getPageCount()
    local page = math.max(1, math.floor(count * SAMPLE_PLACES[#samples]))
    local text
    if not self.is_rolling then
        text = self:pdf_text(page, true)
    elseif page < count then
        -- Not the document's own method, as in page_text().
        text = require("document/credocument").getTextFromXPointers(self.doc, self.doc:getPageXPointer(page),
            self.doc:getPageXPointer(page + 1))
    end
    samples[#samples + 1] = text or ""
    if SAMPLE_PLACES[#samples] then return UIManager:scheduleIn(SAMPLE_REST_S, self.on_language) end

    self.samples = nil
    local middle = table.concat(samples, " ", 2)
    if #middle < MIN_SAMPLE then middle = middle .. " " .. samples[1] end
    local before = self.language
    self.language_is_sure = true
    self.language = language.settled(history.languages[self.checksum], (self.ui.doc_props or {}).language, middle)
    self:tell_model_language()
    if self.language == before then return end
    if self.language then recorder.load_common_words(self.language, true) end
    -- The page the book opened on, if it is still there and was counted.
    if self.view.id == samples.view_id and samples.is_counted then
        self.pv:update({ stats = textstats.count(samples[1], self.language) })
    end
end

function Recorder:tell_model_language()
    -- Saved only when it is sure: it is believed from then on.
    if self.language and self.language_is_sure and history.store then
        history.store:update("book", self.book_id, { text_language = self.language })
        history:book_changed(self.book_id, { text_language = self.language })
        history.languages[self.checksum] = self.language
    end
    if history.model then
        with_model(history.model.set_language, history.model, self.book_id, self.language)
    end
end

local loaded_lists = {}

-- True as long as there is more of it to load; at_once: all of it now.
function recorder.load_common_words(lang, at_once)
    local list = loaded_lists[lang]
    if not list then
        list = { words = {}, at = 1 }
        loaded_lists[lang] = list
        local file_lang = (lang == "no" or lang == "nn") and "nb" or lang
        local file = io.open(PLUGIN_DIR .. "/data/common_words_" .. file_lang .. ".txt", "r")
        if file then
            list.text = file:read("*a")
            file:close()
        end
    end
    if not list.text then return false end
    local began, n = precise_ms(), 0
    while true do
        local from, to = list.text:find("[^\r\n]+", list.at)
        if not from then break end
        local line = list.text:sub(from, to)
        if line:byte() ~= 35 then list.words[line:match("^(.-)%s*$")] = true end -- "#"
        list.at, n = to + 1, n + 1
        if n % 100 == 0 and not at_once and precise_ms() - began > C.SLICE_MS / 2 then return true end
    end
    list.words[""] = nil
    textstats.set_common_words(lang, list.words)
    loaded_lists[lang] = {}
    return false
end

-- Input and windows ----------------------------------------------------------------------

-- The window the reader has in front of them, nil if it is the book.
function Recorder:window_on_top()
    local ui = self.ui
    for widget in UIManager:topdown_widgets_iter() do
        if widget == ui or widget == ui.dialog then return nil end
        if not widget.toast and not widget.invisible then return widget end
    end
    return nil
end

-- What a person does. The rest are things the device says, such as "charging"
-- or "turned on its side".
local BY_HAND = { onGesture = true, onKeyPress = true, onKeyRepeat = true, onKeyRelease = true }

-- Runs before KOReader handles a touch or a key, on every one: keep it tiny.
function Recorder:input(event)
    if not self.pv or not BY_HAND[event.handler] then return end
    local t = recorder.boot()
    local top = self:window_on_top()
    load_soon()
    self.gesture, self.other_gesture = nil, nil
    self.in_input, self.was_covered = true, top ~= nil
    self.pv:input(t, top ~= nil)
    if top then
        self:note_absence(t)
        self.covered_since = t
    end
    if top and not self.windows[top] then self.unseen, self.unseen_since = top, self.last_look end
    if not self.input_pending then
        self.input_pending = true
        UIManager:nextTick(self.on_input_done)
    end
end

function Recorder:input_done()
    if self.has_scrolled then protect("PageUpdate", self.settle_scroll, self) end
    self.input_pending, self.in_input, self.gesture = false, false, nil
    self:look_at_windows()
end

local function is_a(widget, class_name)
    local ok, class = pcall(require, class_name)
    return ok and getmetatable(widget) == class
end

function Recorder:kind_of(widget)
    local ui = self.ui
    if self.marks[widget] then return self.marks[widget] end
    if ui.menu and widget == ui.menu.menu_container then return "menu_top" end
    if ui.config and widget == ui.config.config_dialog then return "menu_bottom" end
    if is_a(widget, "ui/widget/dictquicklookup") then
        return widget.is_wiki and "wikipedia" or "dictionary"
    end
    local toc = ui.toc and ui.toc.toc_menu
    if toc and (widget == toc or widget == toc.show_parent) then return "toc" end
    local search = ui.search
    if search and (widget == search.search_dialog or widget == search.input_dialog
            or widget == search.result_menu or widget == search.wait_button) then
        return "search"
    end
    return "overlay"
end

-- Windows that aren't something the reader opened.
function Recorder:is_ignored(widget)
    local ui = self.ui
    return widget.toast or widget.invisible or widget == self.lock or widget.name == "VirtualKeyboard"
        or widget.name == "ScreenSaver" or Device.screen_saver_mode
        or (ui.dictionary and widget == ui.dictionary.lookup_progress_msg)
        or (ui.wikipedia and widget == ui.wikipedia.lookup_progress_msg)
end

-- Compares the windows with those we know. Called when an input has been handled,
-- when a window has opened without one, and when the book is drawn again.
function Recorder:look_at_windows(mark)
    if not self.pv then return end
    if self.asleep_at then
        self:wake_up()
        if self.asleep_at then return end
    end
    local t = recorder.boot()
    local top = self:window_on_top()
    if mark and top then
        self.marks[top] = mark
        if self.windows[top] then self.windows[top].kind = mark end
    end
    self.pv:cover(t, top ~= nil)
    if top then
        self.covered_since = self.covered_since or t
    else
        self:page_is_back(t)
    end

    local seen = {}
    for widget in UIManager:topdown_widgets_iter() do
        if widget == self.ui or widget == self.ui.dialog then break end
        seen[widget] = true
        if not self.windows[widget] and not self:is_ignored(widget) then
            local t0 = widget == self.unseen and self.unseen_since or t
            local ts, offset = recorder.wall()
            self.windows[widget] = { kind = self:kind_of(widget), t0 = t0, ts = ts - (t - t0),
                offset = offset, slept0 = self.slept, page_view_id = self.view.id }
        end
    end
    self.unseen = nil
    for widget, window in pairs(self.windows) do
        if not seen[widget] then
            self.windows[widget] = nil
            self:end_window(window, t)
        end
    end
    self.last_look = t
end

function Recorder:end_window(window, t)
    local slept = self.slept + (self.asleep_at and t - self.asleep_at or 0) - window.slept0
    self:add_event(window.kind, nil, { ts = window.ts, offset = window.offset,
        page_view_id = window.page_view_id, duration_s = math.max(0, t - window.t0 - slept) })
end

function Recorder:add_event(kind, value, more)
    more = more or {}
    local ts, offset = more.ts, more.offset
    if not ts then ts, offset = recorder.wall() end
    history:add("reader_event", { book_id = self.book_id, ts = ts, utc_offset_min = offset, kind = kind,
        page_view_id = more.page_view_id or self.view.id, value = value, duration_s = more.duration_s,
        idle_s = more.idle_s })
end

-- What the reader marks ----------------------------------------------------------------------

local function utf8_length(text)
    if type(text) ~= "string" then return nil end
    local _, count = text:gsub("[^\128-\191]", "")
    return count
end

function Recorder:onAnnotationsModified(change)
    if not self.pv or type(change) ~= "table" then return end
    local item, index = change[1], change.index_modified
    if type(item) ~= "table" or not index then return end
    if item.drawer then
        -- Without an index it is a change, and an extended highlight is an old one.
        if change.nb_highlights_added == 1 and index > 0 and not change.modify_datetime then
            self:add_event("highlight", utf8_length(item.text))
        end
    elseif not change.nb_highlights_added and not change.nb_notes_added then
        self:add_event("bookmark", index > 0 and 1 or 0)
    end
end

-- Surroundings ---------------------------------------------------------------------------------

function Recorder:note(kind, value, when)
    if value == nil or self.known[kind] == value then return end
    self.known[kind] = value
    self:add_event(kind, value, when)
end

local function powerd()
    return Device.getPowerDevice and Device:getPowerDevice() or Device.powerd
end

local function flag(value)
    if value == nil then return nil end
    return value and 1 or 0
end

function Recorder:look_around(all)
    if not self.pv then return end
    self:note("status_bar", flag(self.ui.view.footer_visible == true))
    self:note("night_mode", flag(G_reader_settings:isTrue("night_mode")))
    if all then
        protect("light", self.look_at_light, self)
        self:look_at_device()
    end
end

-- One failing doesn't cost the others.
function Recorder:look_at_device()
    protect("power", self.look_at_power, self)
    protect("wifi", self.look_at_wifi, self)
    protect("room_light", self.look_at_room, self)
end

function Recorder:look_at_power()
    if Device.hasBattery and not Device:hasBattery() then return end
    self:note("battery", tonumber(powerd():getCapacity()))
    self:note("charging", flag(powerd():isCharging()))
end

function Recorder:look_at_wifi()
    if Device.hasWifiToggle and not Device:hasWifiToggle() then return end
    local network = require("ui/network/manager")
    if network.getWifiState then self:note("wifi", flag(network:getWifiState())) end
end

function Recorder:look_at_light(when)
    if not Device:hasFrontlight() then return end
    self:note("frontlight", tonumber(powerd():frontlightIntensity()), when)
    if Device:hasNaturalLight() then
        self:note("warmth", tonumber(powerd():frontlightWarmth()), when)
    end
end

function Recorder:look_at_room()
    if Device.hasLightSensor and Device:hasLightSensor() then
        local ts, offset = recorder.wall()
        self.known.room_light = nil -- written each time, changed or not
        if Device.isKindle and Device:isKindle() then
            -- KOReader says 0, dark, also when the sensor can't be read.
            local lipc = powerd().lipc_handle
            if not lipc or type(lipc:get_int_property("com.lab126.powerd", "alsLux")) ~= "number" then
                return
            end
        end
        self:note("room_light", tonumber(Device:ambientBrightnessLevel()), { ts = ts, offset = offset })
    end
end

-- A finger sliding over the brightness makes dozens of events: what is left at
-- the end of the page is written once.
function Recorder:onFrontlightStateChanged()
    if not self.pv then return end
    local ts, offset = recorder.wall()
    self.light_changed = { ts = ts, offset = offset }
end

function Recorder:write_light()
    local when = self.light_changed
    self.light_changed = nil
    if when then protect("light", self.look_at_light, self, when) end
end

function Recorder:onReaderFooterVisibilityChange() self:look_around() end
function Recorder:onToggleNightMode() self:look_around() end
function Recorder:onSetNightMode() self:look_around() end

function Recorder:onCharging() if self.pv then self:note("charging", 1) end end
function Recorder:onNotCharging() if self.pv then self:note("charging", 0) end end
function Recorder:onNetworkConnected() if self.pv then self:look_at_wifi() end end
function Recorder:onNetworkDisconnected() if self.pv then self:look_at_wifi() end end

-- Sleep ---------------------------------------------------------------------------------------------

-- KOReader asking for sleep itself comes first: on a Kindle it does that by
-- pressing the power button in software.
function Recorder:expect(cause)
    local t = recorder.boot()
    local hint = self.hint
    if hint and hint.cause == "software" and cause == "button" and t - hint.t <= HINT_S then return end
    self.hint = { cause = cause, t = t }
end

function Recorder:take_cause(t)
    local hint = self.hint
    self.hint = nil
    return hint and t - hint.t <= HINT_S and hint.cause or "unknown"
end

function Recorder:onSuspend()
    self.in_suspend = true
    self:fall_asleep()
end

function Recorder:onResume()
    self.in_suspend = false
    self:wake_up()
end

function Recorder:fall_asleep()
    if not self.pv or self.asleep_at then return end
    self:settle_scroll()
    local t = recorder.boot()
    history:check_clock(t)
    local wait_s = tonumber(G_reader_settings:readSetting("auto_suspend_timeout_seconds"))
    local ok, charging = pcall(function() return powerd():isCharging() end)
    local sleep = self.pv:suspend(t, { cause = self:take_cause(t),
        suspend_setting_s = wait_s and math.max(0, wait_s), charging = ok and charging or nil })
    if not sleep then return end
    self.asleep_at = t
    self:add_event("sleep", sleep.cause, { idle_s = sleep.idle_s })
    UIManager:unschedule(relearn_step)
    UIManager:unschedule(load_step)
    self:tell("asleep")
    -- Soon, because the battery may die asleep. But on a Kindle the sleep picture
    -- is only drawn when KOReader is done with this event.
    self.flush_waits = true
    UIManager:tickAfterNext(self.on_asleep)
end

function Recorder:flush_asleep()
    if not self.flush_waits then return end
    self.flush_waits = false
    history:flush(true, true)
end

-- Awake again when neither KOReader sleeps nor a lock screen is up.
function Recorder:wake_up()
    if not self.pv or not self.asleep_at or self.in_suspend then return end
    if self.lock then
        for widget in UIManager:topdown_widgets_iter() do
            if widget == self.lock then return end
        end
        self.lock = nil
    end
    local t = recorder.boot()
    history:check_clock(t)
    local wake = self.pv:resume(t, self:take_cause(t))
    self.slept = self.slept + math.max(0, t - self.asleep_at)
    if t - self.asleep_at > C.SITTING_GAP_S then
        self.sitting_base = nil -- the view counts from this wake on anyway
    end
    self.asleep_at = nil
    self.last_look = t
    if wake then self:add_event("wake", wake.cause, { duration_s = wake.asleep_s }) end
    self:onFrontlightStateChanged()
    self:flush_asleep()
    -- Asking the device takes time, and someone is waiting for the page.
    self.just_woken = true
    self:tell("woke")
    self:after_paint()
    if self.after_sleep and wake then protect("after_sleep", self.after_sleep, wake.asleep_s) end
end

-- Whether nobody has touched the page for about as long as KOReader waits before it sleeps.
function Recorder:is_sleep_time()
    local wait_s = tonumber(G_reader_settings:readSetting("auto_suspend_timeout_seconds")) or 0
    if wait_s <= 0 or not self.pv or self.asleep_at then return false end
    return math.abs((self.pv:idle(recorder.boot()) or 0) - wait_s) <= C.DOZE_TIMER_OFF_S
end

-- Another plugin, such as a clock, may take the screensaver's place, and then
-- KOReader doesn't say Suspend. Only a window that says it covers the screen
-- counts: a dialog can come up at that moment, too. And only a new one: closing
-- a clock can bring back a full page that was under it.
-- before: [widget] = true for the windows that were there. cause: if nobody has told it yet.
function Recorder:look_for_lock_screen(before, cause)
    if self.pv and not self.in_suspend and not self.asleep_at then
        local top = self:window_on_top()
        if top and not before[top] and top.covers_fullscreen then
            self.lock = top
            -- A button that was just pressed knows better.
            if cause and not (self.hint and recorder.boot() - self.hint.t <= HINT_S) then self:expect(cause) end
            self:fall_asleep()
        end
    end
    self:look_at_windows()
end

-- Hooks -------------------------------------------------------------------------------------------------

local KINDLE_SOURCES = { [1] = "button", [2] = "button", [4] = "cover", [6] = "cover" }

-- { object, name, place, before, after } for everything we listen in on.
function Recorder:taps()
    local function rests() self:settle_scroll() end
    local ui, handlers = self.ui, UIManager.event_handlers or {}
    local has_translator, translator = pcall(require, "ui/translator")
    local function because(cause)
        return function() self:expect(cause) end
    end
    local function kindle(_, source)
        if KINDLE_SOURCES[source] then self:expect(KINDLE_SOURCES[source]) end
    end
    local function opened(kind)
        return function() self:look_at_windows(kind) end
    end
    return {
        -- Not the InputEvent hook: that one also runs when the device reports its
        -- power or charger. Those have handlers of their own; what is left, touches
        -- and keys above all, comes through here.
        { handlers, "__default__", "input", function(event) self:input(event) end },
        { UIManager, "suspend", "sleep_cause", because("software") },
        { Device, "intoScreenSaver", "sleep_cause", function(...)
            kindle(...)
            self.in_screensaver, self.lock_before = true, {}
            for widget in UIManager:topdown_widgets_iter() do self.lock_before[widget] = true end
        end, function()
            self.in_screensaver = false
            self:look_for_lock_screen(self.lock_before)
            self.lock_before = nil
        end },
        -- For windows that nobody touched the screen for, such as one opened by a
        -- timer. With a touch, the look after it is enough.
        { UIManager, "show", "window", nil, function()
            if self.in_input or self.in_screensaver then return end
            -- A clock may come instead of KOReader's sleep, shortly before it.
            if self:is_sleep_time() then return self:look_for_lock_screen(self.windows, "software") end
            self:look_at_windows()
        end },
        { Device, "outofScreenSaver", "sleep_cause", kindle },
        { handlers, "PowerRelease", "sleep_cause", because("button") },
        { handlers, "SleepCoverClosed", "sleep_cause", because("cover") },
        { handlers, "SleepCoverOpened", "sleep_cause", because("cover") },
        -- Lookups open their window some time after the touch.
        { ui.dictionary, "showDict", "window", nil, opened() },
        { ui.wikipedia, "showDict", "window", nil, opened() },
        { has_translator and translator, "_showTranslation", "window",
            function() self.top_before = self:window_on_top() end,
            function()
                local top = self:window_on_top()
                if top ~= self.top_before and is_a(top, "ui/widget/textviewer") then
                    self:look_at_windows("translate")
                end
            end },
        { ui.bookmark, "setBookmarkNote", "window", nil, function()
            -- The keyboard is on top of the editor.
            for widget in UIManager:topdown_widgets_iter() do
                if is_a(widget, "ui/widget/inputdialog") then
                    self.marks[widget] = "note"
                    if self.windows[widget] then self.windows[widget].kind = "note" end
                    break
                end
                if widget == ui then break end
            end
            self:look_at_windows()
        end },
        -- Within a page a PDF scrolls without a PageUpdate.
        { ui.paging, "_gotoPage", "PageUpdate", function(paging, number)
            if number == paging.current_page and self.pv and self:is_scrolling() then self:scrolled() end
        end },
        -- It has come to rest by itself, and is about to be drawn once more.
        { ui.scrolling, "_scroll_done_callback", "PageUpdate", nil, rests },
        -- KOReader puts another one there when its scroll settings change.
        { ui.scrolling, "setInertialScrollCallbacks", "PageUpdate", nil, function()
            if self.hooked then wrap(ui.scrolling, "_scroll_done_callback", "PageUpdate", nil, rests) end
        end },
        { ui.link, "showAsFootnotePopup", "link", nil, function(results)
            if results[1] then
                self.link_result = "footnote"
                self:look_at_windows("footnote")
            end
        end },
        { ui.link, "onGoToExternalLink", "link", nil, function(results)
            if results[1] and self.pv then
                self.link_result = "external"
                self:add_event("link", "external")
            end
        end },
        { ui.link, "onGotoLink", "link", function()
            self.link_result, self.link_view = nil, self.view and self.view.id
            self.top_before = self:window_on_top()
        end, function(results)
            -- A new window means a question or a complaint, not a followed link.
            local top = self:window_on_top()
            if self.pv and results[1] and not self.link_result
                    and (not top or top == self.top_before or self.windows[top]) then
                self:add_event("link", "internal", { page_view_id = self.link_view })
            end
        end },
    }
end

function Recorder:hook()
    if self.hooked then return end
    self.hooked = true
    -- Drawn with every page. A window that closed by itself shows here first.
    if self.ui.view.registerViewModule then
        self.ui.view:registerViewModule("readingprofile", { paintTo = function()
            if self.pv and (next(self.windows) or self.unseen or self.lock or self.covered_since) then
                self.is_painting = true
                protect("window", self.look_at_windows, self)
                self.is_painting = false
            end
        end })
    end
    self.tapped = self:taps()
    for _, tap in ipairs(self.tapped) do
        protect("hook", wrap, tap[1], tap[2], tap[3], tap[4], tap[5])
    end
end

-- Gives KOReader back as it was.
function Recorder:release()
    if not self.hooked then return end
    self.hooked = false
    if self.ui.view.view_modules then self.ui.view.view_modules.readingprofile = nil end
    for _, tap in ipairs(self.tapped) do unwrap(tap[1], tap[2]) end
    UIManager:unschedule(self.on_input_done)
    UIManager:unschedule(self.on_scrolled)
    UIManager:unschedule(self.on_language)
    UIManager:unschedule(self.on_toc)
    self.input_pending, self.in_input = false, false
    UIManager:unschedule(load_step)
    UIManager:unschedule(relearn_step)
    -- Not through tell(): that is silent once recording is off, and this must arrive.
    if self.listener then pcall(self.listener.stopped, self.listener, self.closed) end
end

-- The end ----------------------------------------------------------------------------------------------------

function Recorder:onPreserveCurrentSession()
    self.reloading = true
end

-- Whoever asked while this book was open waits no longer.
function Recorder:gone()
    if history.open_ui == self.ui then history.open_ui = nil end
    history:drop_askers(self.ui)
end

function Recorder:onCloseDocument()
    self.closed = true
    self:gone()
    self:finish(self.reloading and "rerender" or "close")
    if self.unusable and self.checksum then with_others(history.forget_again, history, self.checksum) end
end

function Recorder:note_marks()
    local annotation = self.ui.annotation
    if not annotation or not annotation.getNumberOfHighlightsAndNotes then return end
    local highlights, notes = annotation:getNumberOfHighlightsAndNotes()
    for kind, count in pairs({ highlights = highlights, notes = notes }) do
        if count ~= (history.store:last_book_event(self.book_id, kind) or 0) then
            self:book_event(kind, count)
        end
    end
end

function Recorder:finish(left_by)
    -- What is still in the queue finds nothing to do.
    self.paint_pending, self.flush_waits, self.just_woken, self.has_scrolled = false, false, false, false
    -- Closed before the language was sure: the rest of the question now, else the history
    -- would not say in which language these pages are.
    while self.pv and self.samples do
        local asked = #self.samples
        protect("count_page", self.sample_language, self)
        if self.samples and #self.samples == asked then self.samples = nil end
    end
    self:release()
    local pv = self.pv
    if active == self then active = nil end
    if not pv then return end
    local t = recorder.boot()
    if history.store then
        for _, window in pairs(self.windows) do self:end_window(window, t) end
        self:write_light()
    end
    self.windows = {}
    local elapsed = pv:elapsed(t)
    self:keep(pv:close(t, left_by), self.view, elapsed, t)
    self.pv = nil
    if not history.store then return end
    protect("book_end", function()
        self:note_marks()
        self:note_status()
        history.store:book(self.checksum,
            { rating = self:rating() or false })
        if self.toc_changed then self:add_toc() end
        self:toc_slice(true)
    end)
    self:book_event("close")
    -- At the end of KOReader closing the file does it.
    if not history.stopping then history:flush(left_by ~= "rerender") end
end

-- What was recorded of this book has been deleted: nothing more is written, not even
-- the open page. goes_on: with the next page, as if the book had just been opened.
function Recorder:drop(goes_on)
    self.paint_pending, self.flush_waits, self.just_woken, self.has_scrolled = false, false, false, false
    self.pv, self.view, self.windows, self.light_changed, self.toc_job = nil, nil, {}, nil, nil
    self.unusable, self.entered_by = not goes_on, "open"
    if active == self then active = nil end
    self.is_dropped = true
    self:release()
    self.is_dropped = false
end

function Recorder:handle(event, ...)
    if history.off or not recorder.is_on() then
        if event == "CloseDocument" then
            self.closed = true
            self:gone()
        end
        return
    end
    local handler = self["on" .. event]
    if handler then protect(event, handler, self, ...) end
end

-- For the part that shows something ----------------------------------------------

-- Tells the listener what happened. Its errors stay here, and after too many in
-- one book, in a row or not, it is left out until the next one.
function Recorder:tell(event, ...)
    local listener = self.listener
    if not listener then return end
    local went_well = protect("display", function(...)
        listener[event](listener, ...)
        return true
    end, ...)
    if went_well then return end
    pcall(listener.failed, listener)
    self.listener_errors = (self.listener_errors or 0) + 1
    if self.listener_errors >= C.MAX_ERRORS then
        self.listener = nil
        pcall(listener.stopped, listener, self.closed)
    end
end

-- What is known right now. No model while it is relearning.
function Recorder:now()
    if not self.pv then return nil end
    local elapsed, seen = self.pv:elapsed(recorder.boot()), self.seen
    -- In scroll mode the chapter is the one that is being read, not one of which the
    -- beginning is already on the screen.
    -- Nor before it is known whether a PDF is one of pictures.
    local has_model = not history.relearn and (self.is_rolling or self.is_pictures ~= nil)
    return { store = history.store, model = has_model and history.model or nil,
        page = seen and scroll.pages(seen.from, seen.from + 1)[1].page or self.place.page,
        new_from = seen and seen.from, new_to = seen and (seen.share > 0 and seen.bottom or seen.screen.bottom),
        signature = self.signature, language = self.language, is_scrolling = self:is_scrolling(),
        is_asleep = self.asleep_at ~= nil, page_elapsed_s = elapsed.awake_s,
        sitting_elapsed_s = self:sitting(elapsed) }
end

-- A copy: the page goes on, and may see another sleep.
function Recorder:slept_view()
    local view = self.pv and self.pv.view
    if not view or view.row.sleep_count == 0 then return nil end
    local copy = {}
    for name, value in pairs(view.row) do copy[name] = value end
    return copy
end

-- left: from the predictor. nil without a working model.
function Recorder:ask_model(left)
    if not history.model or history.relearn then return nil end
    local now = self.pv and { start_ts = self.pv.view.row.start_ts,
        has_slept = self.pv:elapsed(recorder.boot()).since_wake }
    return with_model(history.model.predict, history.model, self.book_id, left, now)
end

-- Says when and where a prediction was made.
function Recorder:stamp(row)
    row.ts, row.utc_offset_min = recorder.wall()
    row.book_id, row.page_view_id = self.book_id, self.view.id
    return row
end

function Recorder:add_prediction(row)
    if self.is_dropped then return end
    history:add("prediction", row)
end

function Recorder:add_perf(...)
    history:perf(...)
end

-- The app --------------------------------------------------------------------------------------------------------

function recorder.is_on()
    if history.is_switched_off then return false end
    local settings = G_reader_settings:readSetting(SETTINGS_KEY)
    return type(settings) ~= "table" or settings.recording ~= false
end

-- Whether anything is being recorded: not after too many errors, if the file
-- isn't one we may write to, or while it can't be opened or written. One failure
-- may be bad luck, two in a row are not. The second result names a file problem.
-- The history can be opened and written, whether it is being recorded or not.
local function is_usable()
    return not (history.blocked or history.off or history.stopped or history.failed.open > 1 or history.failed.flush > 1)
end

function recorder.is_running()
    if not recorder.is_on() then return false end
    if history.blocked then return false, history.error end
    if history.off then return false end
    if history.failed.open > 1 or history.failed.flush > 1 then return false, "cant_save" end
    return true
end

function recorder.stop()
    if history.stopping then return end
    history.stopping = true
    history:drop_askers()
    turn_on()
    if active then protect("close", active.finish, active, "close") end
    if history.store or recorder.is_on() then
        protect("stop", function()
            if not history:get(true) then return end
            history:coverage("app_stop")
            history:put_states(true)
            local ok, err = history.store:close()
            history.store = nil
            if not ok then report("flush", err) end
        end)
    end
    history.stopped = true
end

-- The reader's own switch stays as it is: ticked again, all is as it was.
function recorder.switch_off()
    protect("stop", recorder.stop)
    history.stopped = true -- also after an error
    history.is_switched_off, history.is_wanted = true, false
    UIManager:unschedule(load_step)
    UIManager:unschedule(relearn_step)
    UIManager:unschedule(flush_states)
    unwrap(UIManager, "quit")
end

function recorder.is_switched_off() return history.is_switched_off == true end

-- version: the plugin's own, which KOReader takes from _meta.lua.
function recorder.start(version)
    if history.app_seen then return end
    history.plugin_version = version or history.plugin_version
    history.app_seen = true
    if recorder.is_on() then
        local ts, offset = recorder.wall()
        -- Written when the history is opened: starting KOReader must not wait for it.
        history.started = { ts = ts, offset = offset }
    end
    -- Every way out of KOReader comes through here. The one function that stays
    -- wrapped when a book is closed.
    wrap(UIManager, "quit", "stop", function(_, code)
        if code ~= false then recorder.stop() end
    end)
end

-- r: the recorder of the open document, if there is one.
function recorder.set_on(on, r)
    if on == recorder.is_on() and not history.off then return end
    if not on then
        history:drop_askers()
        if r then protect("close", r.finish, r, "close") end
        protect("switch", function()
            if not history:get(true) then return end
            history:coverage("plugin_off")
            history:flush(true)
        end)
    end
    local settings = G_reader_settings:readSetting(SETTINGS_KEY)
    if type(settings) ~= "table" then settings = {} end
    settings.recording = on
    G_reader_settings:saveSetting(SETTINGS_KEY, settings)
    if on then
        turn_on()
        protect("switch", function()
            if not history:get(true) then return end
            history:coverage("plugin_on")
            history:flush()
        end)
        if r then
            r.entered_by = "open"
            r:after_paint()
        end
    end
end

-- The profile ---------------------------------------------------------------------------------------------------

function history:speed_in(id, lang, units)
    local wpm, low, high = self.model:clean_wpm(id)
    return { lang = lang, wpm = wpm, low = low, high = high, units = units, learning = self.model:learning(id) }
end

-- One per language, by the book read last in it. Second result: that of the open book, which
-- may not say its language.
function history:speeds(snap, open_book)
    local model, newest, list = self.model, {}, {}
    for id, book in pairs(model and snap.books or {}) do
        local best = newest[book.lang]
        if book.lang and snap.langs[book.lang].units > 0 and (not best or id == open_book or best ~= open_book
                and (book.last_day > snap.books[best].last_day
                    or book.last_day == snap.books[best].last_day and id > best)) then
            newest[book.lang] = id
        end
    end
    for lang, id in pairs(newest) do list[#list + 1] = self:speed_in(id, lang) end
    table.sort(list, function(a, b) return a.lang < b.lang end)
    local book = model and open_book and snap.books[open_book]
    return list, book and self:speed_in(open_book, book.lang, book.units) or nil
end

-- The book read last in a language.
function history:newest_book(snap, lang, book_id)
    local newest
    for id, book in pairs(lang and snap.books or {}) do
        if id ~= book_id and book.lang == lang and book.last_day and (not newest
                or book.last_day > snap.books[newest].last_day
                or book.last_day == snap.books[newest].last_day and id > newest) then
            newest = id
        end
    end
    return newest
end

-- The same, if the pace in it is settled.
function history:settled_book(snap, lang, book_id)
    if not self.model then return nil end
    local newest = self:newest_book(snap, lang, book_id)
    return newest and finish.settled(snap, self:speed_in(newest, lang), C) and newest or nil
end

-- For a book that is new here: what it is written in, and seconds for so many units and turns, by
-- the pace of the book before it in that language. nil as long as either isn't sure.
function history:new_book(snap, book_id)
    local lang = active and active.language_is_sure and active.language or nil
    if not self:settled_book(snap, lang, book_id) then return nil end
    local model = self.model
    return { lang = lang, predict = function(units, turns)
        return model:predict(book_id, { words = units, pages = turns }).all.mid_s
    end }
end

-- Seconds for so many units and turns in a book that isn't open, by the pace in it, or by that in
-- the last book in its language; and whether that is a first guess, as neither is settled.
-- nil while the pace is still being learned.
function history:pace(snap, lang, book_id)
    local model, book = self.model, book_id and snap.books[book_id]
    if not model then return nil end
    local id = book and finish.settled(snap, self:speed_in(book_id, book.lang, book.units), C) and book_id
        or self:settled_book(snap, lang)
    local is_guess = not id
    if is_guess then
        id = book and not model:learning(book_id) and book_id or self:newest_book(snap, lang)
        if not id or model:learning(id) then return nil end
    end
    return function(units, turns)
        return model:predict(id, { words = units, pages = turns }).all.mid_s
    end, is_guess
end

-- True if the tally and the model know the whole history now. Else why not.
-- is_all: also what KOReader's statistics have of other devices, which may take longer.
function history:is_ready(is_all)
    if not self.model_loaded then with_model(self.load_model, self, true) end
    if self.has_lost_tally then return false, "error" end
    if is_all then with_others(self.begin_others, self) end
    if not self:has_work() and not (is_all and self.others_todo) then return true end
    with_tally(self.load_tally, self)
    local until_ms = precise_ms() + PROFILE_WAIT_MS
    local has_more
    repeat has_more = self:work(true) until not has_more or precise_ms() > until_ms
    if has_more then
        self.is_wanted = true
        relearn_soon()
        return false, "busy"
    end
    if self:has_work() or self.has_lost_tally then return false, "error" end
    self.is_wanted = false
    return true
end

function history:has_file()
    return require("libs/libkoreader-lfs").attributes(self.path, "mode") ~= nil
end

function history:profile(is_all)
    local is_recording = recorder.is_running()
    if not self.store and not self:has_file() then
        return { snap = tally.new(nil, C):snapshot(recorder.wall()), kept = {}, speeds = {},
            is_recording = is_recording }
    end
    if not self:get(true) then return nil, "error" end
    local is_ready, why = self:is_ready(is_all)
    if not is_ready then return nil, why end
    self:feed()
    local kept, err = self.store:get_state(KEPT_KEY)
    if err then return nil, "error" end
    local book_id = active and active.pv and active.book_id or nil
    local snap = self.tally:snapshot(recorder.wall())
    -- They are only read: an error here must not cost the chapter line its model.
    local ok, speeds, speed = pcall(self.speeds, self, snap, book_id)
    if not ok then
        report("profile", speeds)
        speeds = {}
    end
    local predict
    if speed and finish.settled(snap, speed, C) then
        local model = self.model
        predict = function(units, turns)
            return model:predict(book_id, { words = units, pages = turns }).all.mid_s
        end
    end
    return { snap = snap, all = is_all and self:with_elsewhere(snap) or nil, kept = kept or {}, speeds = speeds, predict = predict, book_id = book_id,
        new_book = book_id and function() return self:new_book(snap, book_id) end or nil,
        find = function(checksum) return self.store and self.store:find_book(checksum) end,
        pace = function(lang, id) return self:pace(snap, lang, id) end, is_recording = is_recording }
end

-- Whether recorder.profile() answers without reading anything first.
function recorder.is_loaded()
    return history.tally ~= nil and history.model_loaded and not history:has_work() and not history.has_lost_tally
end

function recorder.profile(is_all)
    local ok, answer, why = pcall(history.profile, history, is_all)
    if ok then return answer, why end
    report("profile", answer)
    return nil, "error"
end

-- The callback is someone else's: its errors count for nothing here.
local function call_back(callback)
    local ok, err = pcall(callback)
    if not ok then report("when_ready", err) end
end

function history.tell_loaded()
    local askers = history.askers
    history:drop_askers()
    for _, asker in ipairs(askers) do call_back(asker[1]) end
end

--[[
Calls back once, when recorder.profile() can answer without a long wait: now if the
saved sums are loaded or there is no history yet, else after they were loaded in a
moment of rest. Several may wait; the same function waits once. Whoever asks while a
book is open waits until that book is closed, all others as long as KOReader runs.
Switching recording off ends it for all. True, or nil if nothing is recorded: then it
never comes.
]]
function recorder.when_ready(callback)
    if not recorder.is_running() or history.has_lost_tally or history.stopping then return nil end
    local ui = history.open_ui
    if history.tally or not ui and not history.store and not history:has_file() then
        call_back(callback)
        return true
    end
    local known
    for _, asker in ipairs(history.askers) do
        if asker[1] == callback then known = asker end
    end
    if not known then
        table.insert(history.askers, { callback, ui = ui })
    elseif known.ui then
        known.ui = ui
    end
    listen()
    load_soon()
    return true
end

-- nil if the history isn't open or can't be read.
function recorder.last_views(count)
    if not history.store then return nil end
    local rows, err = history.store:last_rows("page_view", count)
    if not rows then return nil, err end
    local kept, kept_err = history.store:get_state(KEPT_KEY)
    if kept_err then return nil, kept_err end
    return rows, kept or {}
end

function recorder.keep(kept)
    if not history.store then return false, "error" end
    local ok, err = history.store:set_state(KEPT_KEY, kept)
    if ok then history.dirty = true end
    return ok, err
end

-- `kept` without what it says about one book: the opening line has its id as a key,
-- the tellings about it have it after the colon. `still` goes as a whole: the longest
-- sitting in it may have been in that book.
local function without_book(kept, book_id)
    kept.still, kept.dozed, kept.scene = nil, nil, nil
    if type(kept.opened) == "table" then kept.opened[tostring(book_id)] = nil end
    local told = kept.told
    if type(told) ~= "table" then return kept end
    local function is_about(id)
        return type(id) == "string" and id:match(":(%d+)$") == tostring(book_id)
    end
    for id in pairs(type(told.seen) == "table" and told.seen or {}) do
        if is_about(id) then told.seen[id] = nil end
    end
    if is_about(told.id) then told.id, told.day = nil, nil end
    return kept
end

-- The fingerprint of every book here, with its id.
function history:checksums()
    local list, after = {}, 0
    repeat
        local books = self.store:rows("book", after, 200) or {}
        for _, book in ipairs(books) do list[book.md5], after = book.id, book.id end
    until #books < 200
    return list
end

function history:forget(book_id)
    if not self:get(true) then return false, self.error or "failed" end
    local ok, err = self:flush()
    if not ok or not self.store then return false, err or "failed" end
    if book_id then
        local kept, kept_err = self.store:get_state(KEPT_KEY)
        if kept_err then return false, kept_err end
        local states = { [KEPT_KEY] = kept and without_book(kept, book_id) }
        for _, key in ipairs(recorder.LEARNED) do states[key] = false end
        -- What KOReader's statistics have of it stays out from now on.
        if not self:load_others() then return false, "failed" end
        local others = self.others
        for checksum, id in pairs(self:checksums()) do
            if id == book_id then others:forget(checksum, (recorder.wall())) end
        end
        states[elsewhere.NAME] = others.state
        -- If the book can't be deleted, this isn't true: it is read from the file again.
        self.others, self.others_todo, self.others_seen = nil, nil, nil
        ok, err = self.store:delete_book(book_id, states)
    else
        ok, err = self.store:delete_all()
    end
    if not ok then return false, err end
    local left = err
    local settings = G_reader_settings:readSetting(SETTINGS_KEY)
    if type(settings) == "table" then settings.last_line, settings.last_chapter = nil, nil end

    -- It is gone. Now nothing that knew it may be written again.
    if active and (not book_id or active.book_id == book_id) then
        if book_id then self.still_open = active.checksum end
        active:drop(not book_id)
    end
    self:reset_tally()
    self.others, self.others_seen, self.others_todo = nil, nil, nil
    self.model, self.relearn, self.model_changed = nil, nil, false
    self.waits_for_files, self.trial, self.sittings = nil, nil, nil
    -- With the pages all that was known about the files is gone, too.
    if not book_id then self.shelf, self.has_extras = nil, false end
    self.dom_versions, self.languages = {}, {}
    if not book_id then self.sitting_s, self.left_at = 0, nil end
    protect("facts", self.read_dom_versions, self)
    protect("facts", self.write_facts, self)
    with_model(self.load_model, self, book_id ~= nil)
    self.is_wanted = true
    self:flush()
    relearn_soon()
    return true, left
end

-- Is a model file in use that the reader has put there? Not known before the history was
-- opened, for a book or the profile.
function recorder.uses_own_models()
    return history.shelf and with_shelf(history.shelf.uses_own, history.shelf) or false
end

-- Back to what came with the plugin. The history stays, and is learned from again.
function recorder.use_built_in_models()
    if not recorder.uses_own_models() or not history.store or not history:flush() then return false end
    history.model, history.relearn, history.trial, history.waits_for_files = nil, nil, nil, nil
    with_shelf(history.shelf.go_back, history.shelf)
    with_model(history.load_model, history, true)
    history.is_wanted = true
    history:flush()
    relearn_soon()
    return true
end

function recorder.forget(book_id)
    local done, ok, err = pcall(history.forget, history, book_id)
    if done then return ok, err end
    report("forget", ok)
    return false, "failed"
end

-- For bringing back a saved copy, which needs the file to itself. An open book is closed for
-- the history, as when recording is switched off. keep: a name for a full copy of what is
-- there, made if there is any book. True, and whether it was made; else false and why, and
-- recording goes on.
function recorder.pause(keep)
    if history.paused or not is_usable() or not history:get(true) then return false, "busy" end
    local open_one = active
    if open_one then protect("close", open_one.finish, open_one, "close") end
    history.paused = open_one or true
    local ok, err = history:flush(true)
    local s, is_kept = history.store, false
    if ok then
        local books = s:rows("book", 0, 1, true)
        is_kept = books ~= nil and #books > 0
        if not books then
            ok, err = false, "busy"
        elseif is_kept then
            ok = s:export_jsonl(keep, { share_safe = false })
            err = not ok and "not_kept" or nil
            -- On the disk before the other one gives way.
            pcall(function() require("ffi/util").fsyncDirectory(keep) end)
        end
    end
    if ok then
        -- Should this fail, the store keeps its rows for the next opening, by resume.
        ok, err = s:close()
        history.store = nil
    end
    if ok then return true, is_kept end
    recorder.resume(false)
    if is_kept then os.remove(keep) end
    return false, (err == "full" or err == "not_kept") and err or "busy"
end

-- Whether a saved copy may take the place of what is here: there is nothing, or little.
function recorder.is_little()
    if history.paused or not is_usable() then return false end
    if not history.store and not history:has_file() then return true end
    -- With the pages that still wait, or the question would count others than this did.
    if not recorder.file() then return false end
    local here = require("readingprofile_import").here(history.path, require("lua-ljsqlite3/init"))
    return here ~= nil and here.is_little
end

-- The history's file, with everything in it; it is made if there is none yet.
function recorder.file()
    if not history:get(true) or not history:flush() then return nil, history.error or "failed" end
    return history.path
end

-- Opening reads everything anew. is_other: another history is in the file now, and nothing
-- that knew the old one may be written into it.
function recorder.resume(is_other)
    local open_one = history.paused
    if not open_one then return end
    history.paused = false
    if is_other then
        history.sitting_s, history.left_at = 0, nil
        history.samples, history.perf_views, history.last_view_s = {}, 0, nil
        history.dirty, history.unsaved_views = false, 0
    end
    if open_one ~= true then
        open_one.view, open_one.windows, open_one.light_changed = nil, {}, nil
        open_one.entered_by = "open"
        -- With the next drawing, as if the book had just been opened.
        if not open_one.closed then open_one:after_paint() end
    end
    if not history:get(true) then return end
    -- Days without reading count from here on, or don't, as nothing is being recorded.
    if is_other then history:coverage(recorder.is_on() and "plugin_on" or "plugin_off") end
    with_model(history.load_model, history, true)
    history.is_wanted = true
    history:flush()
    relearn_soon()
end

function recorder.export(path, share_safe)
    local ok, err, rows
    local done = pcall(function()
        for _ = 1, 2 do
            local s = history:get(true)
            if not s then
                err = history.error or "failed"
                return
            end
            if history:flush() == false and not history.store then
                err = history.error or "failed"
                return
            end
            ok, err, rows = history.store:export_jsonl(path, { share_safe = share_safe })
            if ok or not LOST[err] then return end
            history:recover()
        end
    end)
    if not done then return false, "failed" end
    return ok == true, err, rows
end

return recorder
