-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The line when a book is opened: "Done around 9 January", for four seconds.

    opening.wait(ui, recorder)    after ReaderReady: shows it once the page is drawn
                                  and the sums of the history are loaded. If the reader
                                  was turning pages then, or a window was open, it comes
                                  at the next rest, but only within the first pages.
        -> waiting                waiting:turned() at every PageUpdate, waiting:close();
                                  waiting.sampler counts a few pages of a book that is new here
                                  Before all that it looks whether the reader drifted
                                  off the last time, see "Drifted off" below
    opening.wait(ui, recorder, slept)
                                  after a sleep with the book open, on the page view `slept`:
                                  only that, nothing else is said
                                  A book that was left some days ago: where the scene began, see "Where the scene began"
    opening.is_long(asleep_s)     whether a sleep is long enough for it
    opening.show_now(ui) -> shown, why
                                  when asked for, as often as wanted. why: "busy",
                                  "error" or "early"
    opening.words(data, is_asked) -> { big, say }, kept | nil
        data = profile.read(ui); kept is what recorder.keep has to remember

It lies above the status bar like KOReader's notifications: any touch or key closes
it and still reaches the book. At most once per book and day, and not when the
reader has only looked elsewhere for a moment. While the end of the book isn't known, it says
when the chapter will be finished. A book that is new here has a line of its own on its first
day: how many evenings it will take this reader. Before the first real line it says, once
a day, that it is too early. If anything else is unknown or fails there is no line, and nobody notices.
]]

local Device = require("device")
local Event = require("ui/event")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")
local constants = require("readingprofile_constants")

local C = constants.defaults
local Screen = Device.screen

local SHOWN_S = 4
-- With something to tap: it must be read, and then decided upon.
local SHOWN_WITH_TAP_S = 10
-- "A usual sitting" is the median of this many days, as in finish.opening.
local USUAL_DAYS = 28
-- Seconds of rest before it comes, and how many page turns it waits for them.
local REST_S = 2
local MOST_TURNS = 5
-- How often it rests again while the chapter is being counted.
local MOST_WAITS = 4
-- In a book that is new here, which begins with a title and a list of contents, and is counted first.
local MOST_NEW_TURNS, NEW_SHARE = 15, 0.02
-- A chapter that is over sooner than this isn't worth a time, and nobody reads on for longer than this.
local SHORT_S, LONG_S = 300, 3 * 3600
-- The day of the open days in `kept`: { day = 20800, [book_id as text] = true }.
local SEEN = "opened"
-- The last day on which it said that nothing is known yet.
local EARLY = "early"
-- The beginning of the last page view about which "drifted off" was said.
local DOZED = "dozed"
-- The book and the day of the last line about a scene: "12:20800".
local SCENE = "scene"
-- Between two slices of the search for it.
local SCENE_BREAK_S = 0.05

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
    UIManager:scheduleIn(self.on_tap and SHOWN_WITH_TAP_S or SHOWN_S, self.timeout)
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

--[[
With on_tap a tap on the band is ours alone. KOReader gives every event to the window
below a toast, whatever we return, so this one gets a name that nobody listens to.
A finger is first a "touch" and then the "tap": the first must not close the band.
]]
function Band:handleEvent(event)
    local ges = self.on_tap and self.sheet and event.handler == "onGesture" and event.args[1]
    if ges and ges.pos and ges.pos:intersectWith(self.dimen) then
        if ges.ges == "touch" then return end
        if ges.ges == "tap" then
            event.handler = "onReadingProfileBandTapped"
            self:leave()
            UIManager:nextTick(self.on_tap)
            return
        end
    end
    return InputContainer.handleEvent(self, event)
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

-- Said today, or the book was only closed for a moment. Second result: what was said today.
local function is_said(data, is_asked)
    local snap, name = data.snap, tostring(data.book_id)
    local seen = data.kept[SEEN]
    if type(seen) ~= "table" or seen.day ~= snap.today then seen = { day = snap.today } end
    local last = snap.sittings[#snap.sittings]
    return not is_asked and (seen[name] or last and last.book_id == data.book_id
        and data.now_ts - last.end_ts < C.SITTING_GAP_S), seen
end

local function keep_said(data, seen, is_asked)
    local now_kept, now_seen = {}, { [tostring(data.book_id)] = true }
    for key, value in pairs(data.kept) do now_kept[key] = value end
    for key, value in pairs(seen) do now_seen[key] = value end
    -- Asked for, it doesn't take the place of the one that comes by itself.
    if not is_asked then now_kept[SEEN] = now_seen end
    return now_kept
end

-- Whether the end of the chapter may be said: what was said today, or nil.
local function may_say_chapter(data, is_asked)
    local book = data.snap.books[data.book_id]
    if data.parts.left or not data.book_id or book and book.finished_day then return nil end
    local is_over, seen = is_said(data, is_asked)
    return not is_over and seen or nil
end

-- While too little is known for the end of the book: the end of the chapter.
local function chapter_words(data, is_asked)
    local chapter, seen = data.chapter, may_say_chapter(data, is_asked)
    if not seen or type(chapter) ~= "table" or chapter.left_s < SHORT_S or chapter.left_s > LONG_S then return nil end
    local profile = require("readingprofile_profile")
    return { big = profile.headline({ chapter.is_book and "road.finish_book" or "road.finish",
            { at = profile.at(chapter.left_s) } }, data.env),
        say = profile.text({ "open.s1", { left_s = math.max(60, chapter.left_s) }, 1 }, data.env) },
        keep_said(data, seen, is_asked)
end

-- A book that is new here: how long it will take, and how it compares with the last ones.
local function new_words(data, is_asked)
    local new = data.parts.fit
    if not new then return nil end
    local is_over, seen = is_said(data, is_asked)
    if is_over then return nil end
    local profile = require("readingprofile_profile")
    local told = require("readingprofile_fit").told(new)
    return { big = profile.headline({ new.is_evening and "open.evenings" or "open.days", { days = new.days } }, data.env),
        say = told and profile.text({ "open.s_" .. told, new[told] }, data.env) or nil },
        keep_said(data, seen, is_asked)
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
    if not left then
        local spec, kept = new_words(data, is_asked)
        if not spec then spec, kept = chapter_words(data, is_asked) end
        if spec or is_asked then return spec, kept end
        return early_words(data)
    end
    if not book or book.finished_day and not is_asked then return nil end

    local is_over, seen = is_said(data, is_asked)
    if is_over then return nil end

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

    local kept = keep_said(data, seen, is_asked)
    kept.said = said
    return { big = big, say = second }, kept
end

-- Showing ------------------------------------------------------------------------------

local function is_covered(ui, recorder)
    if recorder:window_on_top() then return true end
    -- A notification would lie over it, or under it.
    local top = UIManager:getTopmostVisibleWidget()
    return top ~= ui and top ~= ui.dialog
end

local function chapter_left(ui)
    local display = ui.readingprofile and ui.readingprofile.display
    return display and display:chapter_left()
end

local function show_band(ui, spec, on_tap)
    local footer = ui.view.footer
    spec.bottom = ui.view.footer_visible and footer and footer:getHeight() or 0
    local screen = require("readingprofile_screen")
    UIManager:show(Band:new{ sheet = screen.band(spec, Screen:getWidth(), Screen:getHeight()), on_tap = on_tap })
end

local function show(ui, is_asked, data)
    if not data then
        local why
        data, why = require("readingprofile_profile").read(ui)
        if not data then return false, why end
    end
    if not data.parts.left then data.chapter = chapter_left(ui) end
    local spec, kept = opening.words(data, is_asked)
    if not spec then return false, "early" end
    show_band(ui, spec)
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

-- Drifted off --------------------------------------------------------------------------

function opening.is_long(asleep_s) return asleep_s >= C.DOZE_AWAY_S end

-- Where the found page is now, or nil if it can't be told: its number, and that number as
-- KOReader's status bar has it.
local function place_now(ui, found)
    local doc, xp, page = ui.document, found.start_xp, found.page
    if ui.rolling then
        if not xp or not doc:isXPointerInDocument(xp) then return nil end
        page = doc:getPageFromXPointer(xp)
    elseif found.page_count ~= doc:getPageCount() then
        return nil
    end
    if not page or page < 1 or page >= ui:getCurrentPage() then return nil end
    if ui.rolling and ui.pagemap and ui.pagemap:wantsPageLabels() then
        -- Before the first of the printed pages there is none.
        local ok, label = pcall(ui.pagemap.getXPointerPageLabel, ui.pagemap, xp, true)
        if ok and label and label ~= "" then return page, label end
        return page, page
    elseif doc:hasHiddenFlows() then
        return page, doc:getPageNumberInFlow(page)
    end
    return page, page
end

-- KOReader's own "go back" leads to where the reader was.
local function go_to(ui, page, xp)
    if not ui.document then return end
    ui.link:addCurrentLocationToStack()
    ui:handleEvent(xp and ui.rolling and Event:new("GotoXPointer", xp) or Event:new("GotoPage", page))
end

-- Says it, once for each sleep. slept: the page view on which the device fell asleep.
local function show_doze(ui, slept)
    local recorder = require("readingprofile_recorder")
    local rows, kept = recorder.last_views(C.DOZE_VIEWS + MOST_TURNS + 1)
    local found = rows and require("readingprofile_doze").find(slept, rows, (recorder.wall()), C)
    if not found then return false end
    local page, label = place_now(ui, found)
    if not page then return false end
    local profile = require("readingprofile_profile")
    local env, can_tap = profile.env(), Device:isTouchDevice()
    show_band(ui, { big = profile.headline({ "doze.big", { page = label } }, env),
        say = can_tap and profile.text({ "doze.s1" }, env) or nil },
        can_tap and function() go_to(ui, page, found.start_xp) end or nil)
    kept[DOZED] = slept.start_ts
    recorder.keep(kept)
    return true
end

-- Where the scene began ------------------------------------------------------------------

local function scene_key(data) return data.book_id .. ":" .. data.snap.today end

-- The search, if this book was read before and left some days ago; else nil.
local function look_for_scene(ui, recorder, data)
    local book = data.book_id and data.snap.books[data.book_id]
    if not book or not book.last_day or book.finished_day or data.kept[SCENE] == scene_key(data)
            or data.snap.today - book.last_day < C.SCENE_AWAY_DAYS then return nil end
    return require("readingprofile_scene").new(ui, recorder.language_is_sure and recorder.language or nil)
end

local function show_scene(ui, data, found)
    local profile = require("readingprofile_profile")
    local can_tap = Device:isTouchDevice()
    show_band(ui, { big = profile.headline({ "scene." .. found.kind, { pages = found.pages } }, data.env),
        say = can_tap and profile.text({ "scene.s1" }, data.env) or nil },
        can_tap and function() go_to(ui, found.page) end or nil)
    local kept = {}
    for key, value in pairs(data.kept) do kept[key] = value end
    kept[SCENE] = scene_key(data)
    require("readingprofile_recorder").keep(kept)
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
    if self.slept then
        local slept = self.slept
        self.slept = nil
        if show_doze(ui, slept) then return self:stop() end
        self.is_moving = true
        UIManager:nextTick(self.on_rest)
        return
    end
    if self.is_wake then return self:stop() end
    -- Two steps with a pause between them, so that a touch never waits for both.
    local profile = require("readingprofile_profile")
    -- The pages of a new book are still being counted: a long first chapter goes before them. The
    -- history is read once they are.
    if self.sampler and self.sampler:is_working() then return self:wait_more() end
    if not self.data then
        local why
        self.data, why = profile.read(ui, true)
        -- The last pages of the book before may not be added up yet.
        if why == "busy" and self.waits < MOST_WAITS then
            self.waits = self.waits + 1
            return self:wait_more()
        end
        if not self.data then return self:stop() end
        self.is_moving = true
        UIManager:nextTick(self.on_rest)
        return
    end
    -- Only where the book was opened: whoever turns a page is reading again.
    if self.turns == 0 and self.scene == nil then
        local ok, found = pcall(look_for_scene, ui, self.recorder, self.data)
        if not ok then profile.report("the scene", found) end
        self.scene = ok and found or false
    end
    if self.turns == 0 and self.scene then
        local ok, more = pcall(self.scene.slice, self.scene)
        if ok and more then return self:wait_more(SCENE_BREAK_S) end
        local found = ok and self.scene:result()
        self.scene = false
        if not ok then profile.report("the scene", more) end
        if found then
            self:stop()
            return show_scene(ui, self.data, found)
        end
    end
    local is_waiting = self:waits_for_sample()
    -- It wasn't a new book after all, and the first pages are over.
    if not self.may_be_new and self.turns > MOST_TURNS then return self:stop() end
    if is_waiting then return self:wait_more() end
    -- The chapter is still being counted. What was read of the history holds until a page is turned.
    if self.waits < MOST_WAITS and may_say_chapter(self.data) and chapter_left(ui) == true then
        self.waits = self.waits + 1
        return self:wait_more()
    end
    self:stop()
    profile.add_day(self.data)
    profile.add_fit(self.data, ui)
    show(ui, false, self.data)
end

function Waiting:wait_more(seconds)
    self.is_moving = true
    UIManager:unschedule(self.on_rest)
    UIManager:scheduleIn(seconds or REST_S, self.on_rest)
end

-- A new book, and enough known of the reader: a few of its pages are counted first.
function Waiting:waits_for_sample()
    local fit, data = require("readingprofile_fit"), self.data
    if not data.book_id or not data.parts.recording or not self.ui.rolling
            or not fit.is_new(data.snap, data.book_id, require("readingprofile_profile").place(self.ui))
            or not fit.time(data.snap, 1) then
        self.may_be_new = false
        return false
    end
    if not self.sampler then
        self.sampler = require("readingprofile_sampler").new(self.ui, self.recorder)
        self.sampler:start()
    end
    return self.sampler:is_working()
end

-- Every turn begins the rest anew. It is ours only at the start of the reading.
function Waiting:turned()
    if self.sampler then self.sampler:turned() end
    if self.is_over or not self.page then return end
    local page = self.ui:getCurrentPage()
    if page == self.page then return end
    self.page, self.turns = page, self.turns + 1
    if self.turns > (self.may_be_new and MOST_NEW_TURNS or MOST_TURNS) then return self:stop() end
    self:rest()
end

function Waiting:rest()
    self.is_moving, self.is_put_off, self.data = true, false, nil
    UIManager:unschedule(self.on_rest)
    UIManager:scheduleIn(REST_S, self.on_rest)
end

-- The page view before this opening, or the one the device has just slept on, if it is
-- about this book, the device fell asleep over it, and nothing was said about it yet.
function Waiting:look_for_sleep(slept)
    local recorder = require("readingprofile_recorder")
    local rows, kept = recorder.last_views(1)
    if not rows then return end
    slept = slept or rows[1]
    if slept and slept.book_id == self.recorder.book_id and kept[DOZED] ~= slept.start_ts
            and require("readingprofile_doze").is_asleep(slept, (recorder.wall()), C) then
        self.slept = slept
    end
end

function Waiting:stop()
    self.is_over = true
    if self.ui.view.view_modules then self.ui.view.view_modules.readingprofile_opening = nil end
    UIManager:unschedule(self.on_rest)
end

function Waiting:close()
    if self.sampler then self.sampler:stop() end
    self:stop()
end

function opening.wait(ui, recorder, slept)
    local self = setmetatable({ ui = ui, recorder = recorder, turns = 0, waits = 0, is_wake = slept ~= nil }, Waiting)
    local function safely(step, ...)
        local ok, err = pcall(step, self, ...)
        if ok then return end
        self:stop()
        require("readingprofile_profile").report("the opening line", err)
    end
    self.on_rest = function() safely(self.try) end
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
            self.may_be_new = ui.rolling ~= nil and self.page <= 1 + NEW_SHARE * ui.document:getPageCount()
            safely(self.look_for_sleep, slept)
            if self.is_wake then
                -- The sums aren't needed for this.
                if not self.slept then return self:stop() end
                self.is_ready = true
                return self.on_rest()
            end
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
