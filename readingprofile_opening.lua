-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The line when a book is opened: "Done around 9 January", for four seconds.

    opening.wait(ui, recorder)    after ReaderReady: shows it once the page is drawn
                                  and the sums of the history are loaded. If the reader
                                  was turning pages then, or a window was open, it comes
                                  at the next rest, but only within the first pages.
        -> waiting                waiting:turned() at every PageUpdate, waiting:stop()
    opening.show_now(ui) -> shown, why
                                  when asked for, as often as wanted. why: "busy",
                                  "error" or "early"
    opening.words(data, is_asked) -> { big, say }, kept | nil
        data = profile.read(ui); kept is what recorder.keep has to remember

It lies above the status bar like KOReader's notifications: any touch or key closes
it and still reaches the book. At most once per book and day, and not when the
reader has only looked elsewhere for a moment. Before the first real line it says, once
a day, that it is too early. If anything else is unknown or fails there is no line, and nobody notices.
]]

local Device = require("device")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")
local constants = require("readingprofile_constants")

local C = constants.defaults
local Screen = Device.screen

local SHOWN_S = 4
-- "A usual sitting" is the median of this many days, as in finish.opening.
local USUAL_DAYS = 28
-- Seconds of rest before it comes, and how many page turns it waits for them.
local REST_S = 2
local MOST_TURNS = 5
-- The day of the open days in `kept`: { day = 20800, [book_id as text] = true }.
local SEEN = "opened"
-- The last day on which it said that nothing is known yet.
local EARLY = "early"

local opening = {}

-- The band ----------------------------------------------------------------------------

local Band = InputContainer:extend{
    name = "readingprofile_opening",
    -- Always on top, gets every event and keeps none.
    toast = true,
}

function Band:init()
    self.dimen = self.sheet.dimen
end

function Band:paintTo(bb, x, y)
    if self.sheet then self.sheet:paintTo(bb, x, y) end
end

function Band:onShow()
    UIManager:setDirty(self, "ui", self.dimen)
    self.timeout = function()
        self.timeout = nil
        self:leave()
    end
    UIManager:scheduleIn(SHOWN_S, self.timeout)
end

function Band:leave()
    if self.sheet then UIManager:close(self) end
end

function Band:onCloseWidget()
    if self.timeout then UIManager:unschedule(self.timeout) end
    if self.sheet then self.sheet:free() end
    self.timeout, self.sheet = nil, nil
    UIManager:setDirty(nil, "ui", self.dimen)
end

-- Nothing is returned, so the book gets the event, too.
for _i, event in ipairs({ "KeyPress", "KeyRepeat", "Gesture", "Suspend", "CloseDocument", "SetRotationMode",
    "ScreenResize", "SetDimensions" }) do
    Band["on" .. event] = function(self) self:leave() end
end

-- InputContainer has its own ideas about these.
for _i, event in ipairs({ "IgnoreTouchInput", "Resume", "PhysicalKeyboardDisconnected", "Input" }) do
    Band["on" .. event] = function() end
end

-- The words ---------------------------------------------------------------------------

local function usual_sitting(snap)
    local lengths = {}
    for _i, sitting in ipairs(snap.sittings) do
        if sitting.day >= snap.today - USUAL_DAYS and sitting.day < snap.today then
            lengths[#lengths + 1] = sitting.read_s
        end
    end
    table.sort(lengths)
    return lengths[math.floor((#lengths + 1) / 2)]
end

-- For a reader about whom too little is known. Once a day, and never after a real line.
local function early_words(data)
    local snap, kept = data.snap, data.kept
    if not data.book_id or not data.parts.recording or kept[SEEN] or kept[EARLY] == snap.today then return nil end
    local book = snap.books[data.book_id]
    if book and book.finished_day then return nil end
    for _i, speed in ipairs(data.speeds or {}) do
        if require("readingprofile_finish").settled(snap, speed, C) then return nil end
    end
    local now_kept = {}
    for key, value in pairs(kept) do now_kept[key] = value end
    now_kept[EARLY] = snap.today
    local profile = require("readingprofile_profile")
    return { big = profile.headline({ "open.early" }, data.env), say = profile.text({ "open.early_s" }, data.env) }, now_kept
end

function opening.words(data, is_asked)
    local finish = require("readingprofile_finish")
    local phrases = require("readingprofile_phrases")
    local profile = require("readingprofile_profile")
    local snap, live, left = data.snap, data.live, data.parts.left
    local book = live and snap.books[live.book_id]
    if not left and not is_asked then return early_words(data) end
    if not left or not book or book.finished_day and not is_asked then return nil end

    local seen, name = data.kept[SEEN], tostring(live.book_id)
    if type(seen) ~= "table" or seen.day ~= snap.today then seen = { day = snap.today } end
    if seen[name] and not is_asked then return nil end
    local last = snap.sittings[#snap.sittings]
    if not is_asked and last and last.book_id == live.book_id and data.now_ts - last.end_ts < C.SITTING_GAP_S then return nil end

    local line = finish.opening(live, snap, left, data.parts.day, { ts = data.now_ts, utc_offset_min = data.offset })
    if not line then return nil end
    local values = { title = book.title, left_s = left.left_s, todo = left.chapters_left,
        percent = math.floor(100 * (live.page - 1) / live.page_count), usual_s = usual_sitting(snap) }
    for key, value in pairs(line.values) do values[key] = value end
    values.soon = values.day ~= nil and values.day <= snap.today + 1

    local said = data.kept.said
    local function say(key, as_text)
        local variant
        variant, said = phrases.choose(key, values, snap.today, said)
        return variant and (as_text or profile.text)({ key, values, variant }, data.env)
    end
    local big = say("open." .. line.key, profile.headline)
    if not big then return nil end
    local second = say(line.key == "left" and "open.where" or "open.s1")

    local kept, now_seen = {}, { [name] = true }
    for key, value in pairs(data.kept) do kept[key] = value end
    for key, value in pairs(seen) do now_seen[key] = value end
    kept.said, kept[SEEN] = said, now_seen
    -- Asked for, it doesn't take the place of the one that comes by itself.
    if is_asked then kept[SEEN] = data.kept[SEEN] end
    return { big = big, say = second }, kept
end

-- Showing ------------------------------------------------------------------------------

local function is_covered(ui, recorder)
    if recorder:window_on_top() then return true end
    -- A notification would lie over it, or under it.
    local top = UIManager:getTopmostVisibleWidget()
    return top ~= ui and top ~= ui.dialog
end

local function show(ui, is_asked, data)
    if not data then
        local why
        data, why = require("readingprofile_profile").read(ui)
        if not data then return false, why end
    end
    local spec, kept = opening.words(data, is_asked)
    if not spec then return false, "early" end
    local footer = ui.view.footer
    spec.bottom = ui.view.footer_visible and footer and footer:getHeight() or 0
    local screen = require("readingprofile_screen")
    UIManager:show(Band:new{ sheet = screen.band(spec, Screen:getWidth(), Screen:getHeight()) })
    require("readingprofile_recorder").keep(kept)
    return true
end

function opening.show_now(ui)
    -- The one before goes: two would lie on each other.
    for widget in UIManager:topdown_widgets_iter() do
        if widget.name == Band.name then
            widget:leave()
            break
        end
    end
    return show(ui, true)
end

local Waiting = {}
Waiting.__index = Waiting

-- The page is still, and the sums are loaded.
function Waiting:try()
    local ui = self.ui
    self.is_moving = false
    if self.is_over or not self.is_ready then return end
    if not ui.document or require("apps/reader/readerui").instance ~= ui then return self:stop() end
    -- The next drawing of the page starts it again.
    if self.recorder.asleep_at or is_covered(ui, self.recorder) then
        self.is_put_off = true
        return
    end
    -- Two steps with a pause between them, so that a touch never waits for both.
    local profile = require("readingprofile_profile")
    if not self.data then
        self.data = profile.read(ui, true)
        if not self.data then return self:stop() end
        self.is_moving = true
        UIManager:nextTick(self.on_rest)
        return
    end
    self:stop()
    profile.add_day(self.data)
    show(ui, false, self.data)
end

-- Every turn begins the rest anew. It is ours only at the start of the reading.
function Waiting:turned()
    if self.is_over or not self.page then return end
    local page = self.ui:getCurrentPage()
    if page == self.page then return end
    self.page, self.turns = page, self.turns + 1
    if self.turns > MOST_TURNS then return self:stop() end
    self:rest()
end

function Waiting:rest()
    self.is_moving, self.is_put_off, self.data = true, false, nil
    UIManager:unschedule(self.on_rest)
    UIManager:scheduleIn(REST_S, self.on_rest)
end

function Waiting:stop()
    self.is_over = true
    if self.ui.view.view_modules then self.ui.view.view_modules.readingprofile_opening = nil end
    UIManager:unschedule(self.on_rest)
end

function opening.wait(ui, recorder)
    local self = setmetatable({ ui = ui, recorder = recorder, turns = 0 }, Waiting)
    self.on_rest = function()
        local ok, err = pcall(self.try, self)
        if not ok then
            self:stop()
            require("readingprofile_profile").report("the opening line", err)
        end
    end
    -- Drawn with every page, also when a window goes away.
    if ui.view.view_modules then
        ui.view:registerViewModule("readingprofile_opening", { paintTo = function()
            if self.is_put_off and not self.is_over then self:rest() end
        end })
    end
    -- Two rounds: the first page is drawn in the first one, and counted after it.
    UIManager:tickAfterNext(function()
        UIManager:tickAfterNext(function()
            if self.is_over or not ui.document then return end
            self.page = ui:getCurrentPage()
            -- Loading the sums takes a slow device a second, in which a tap would have
            -- to wait. So it isn't done for this line: after KOReader's start it comes
            -- when they were loaded in a moment of rest.
            require("readingprofile_recorder").when_ready(function()
                self.is_ready = true
                if not self.is_moving then self.on_rest() end
            end)
        end)
    end)
    return self
end

return opening
