-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The profile page: one full-screen window that turns like a book.

    profile.open(ui, actions)              the story
    profile.recorded(ui)                   what is recorded
    profile.choose_book(ui, title, pick, no_history)
                                           pick(book_id, book, window)
        actions = { copy = function(share_safe), no_history = function() }
        no_history() is called when the history can't be opened, and the page closes
    profile.read(ui, is_day_later) -> data | nil, why
                                           the history, and what is left of the open book
    profile.add_day(data)                  the finish day, if it was left for later
    profile.add_fit(data, ui)              what a new book is like for this reader, once a sample of it
                                           is counted
    profile.load(ui) -> data | nil, why    the same with all that the page is made of
    profile.live(ui, book_id)              the open book, for finish and story
    profile.report(place, err)             one line in the log, without titles or paths

The history is asked once, when the page opens. After that only one screen exists
at a time: the last one is freed before the next is made.

A view is { spec, ... } as in readingprofile_details, or the story: { at = n }.
The window keeps those on the way to the one in front; "×", Back and a swipe down
go one back, and from the first one out.
]]

local BD = require("ui/bidi")
local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local _ = require("readingprofile_l10n")
local T = require("ffi/util").template
local backmatter = require("readingprofile_backmatter")
local constants = require("readingprofile_constants")
local finish = require("readingprofile_finish")
local phrases = require("readingprofile_phrases")
local recorder = require("readingprofile_recorder")
local screen = require("readingprofile_screen")
local scroll = require("readingprofile_scroll")
-- The rest of the profile is loaded with the page: the opening line needs only this,
-- and most of the time KOReader needs neither.

local C = constants.defaults
local Screen = Device.screen

-- How e-ink is refreshed when a page is turned. "partial" is what KOReader's books
-- use: no flash, but a full refresh every few pages, as the reader has set it. If big
-- letters leave traces on a device, "flashui" or "full" flashes at every turn.
local TURN_REFRESH = "partial"
-- Coming and going, over a page that looks quite different.
local OPEN_REFRESH = "flashui"
-- Seconds until the history is asked again, while it is being read.
local RETRY_S = 1
-- Part of the width where a tap goes back, as in KOReader's books.
local BACK_ZONE = 1 / 4

local profile = {}

function profile.report(place, err)
    logger.warn("ReadingProfile: problem in", place, tostring(err):match("[%w_]+%.lua:%d+") or "")
end

-- Texts -------------------------------------------------------------------------

function profile.env(no_titles)
    local ts, offset = recorder.wall()
    return _.env({ is_24h = not G_reader_settings:isTrue("twelve_hour_clock"),
        today = math.floor((ts + 60 * offset) / 86400), no_titles = no_titles })
end

-- A title that runs the other way than the sentence would take the full stop and
-- the numbers behind it along. Cut here, so that phrases doesn't cut off the end sign.
local MOST_LETTERS = 56

local function isolated(title)
    local is_rtl = title:find("[\214-\223]") or title:find("\224[\160-\163]")
    if not is_rtl == not BD.mirroredUILayout() then return title end
    local letters = util.splitToChars(title)
    if #letters > MOST_LETTERS then title = table.concat(letters, "", 1, MOST_LETTERS) .. "…" end
    return BD.auto(title)
end

function profile.text(item, env)
    if not item then return nil end
    local values = {}
    for name, value in pairs(item[2] or {}) do
        values[name] = (name == "title" or name == "title2") and type(value) == "string" and isolated(value) or value
    end
    return phrases.text(item[1], values, env, item[3])
end

-- What the page is made of ----------------------------------------------------------

-- Pages of each division that begins at one of these pages.
local function sizes(starts, page_count)
    local list = {}
    for i, start in ipairs(starts) do list[i] = math.max(0, (starts[i + 1] or page_count + 1) - start) end
    return list
end

local function number_at(starts, page)
    local no = 0
    for i, start in ipairs(starts) do
        if start <= page then no = i end
    end
    return no
end

function profile.live(ui, book_id)
    local doc, toc = ui.document, ui.toc
    local page, page_count = ui:getCurrentPage(), doc:getPageCount()
    local live = { book_id = book_id, page = page, page_count = page_count, chapter_pages = {}, chapter_no = 0,
        chapter_share = 0, pages_left = doc:getTotalPagesLeft(page) + 1 }
    -- The notes and the index behind the story aren't left to read. For who is reading
    -- them there is no such end any more.
    live.is_scrolling = scroll.is_on(ui)
    local in_view = live.is_scrolling and scroll.screen(ui)
    local parts_of = backmatter.parts(toc and toc.toc, page_count)
    local back, story = parts_of.back, parts_of.story or 1
    if not back or back <= (in_view and in_view.top + 1 or page) then back = nil end
    if back then live.pages_left = live.pages_left - doc:getTotalPagesLeft(back) - 1 end
    if not in_view then live.pages_left = math.max(1, live.pages_left) end
    -- Two pages side by side mostly have one number.
    local at_once = ui.rolling and doc:getVisiblePageNumberCount() or 1
    live.screens_left = math.ceil(live.pages_left / at_once)
    if in_view then
        -- KOReader's page is the last one in view in a PDF. Counted from the top of the screen.
        live.pages_left = live.pages_left + page - 1 - in_view.top
        live.screens_left = live.pages_left
    end
    -- What is known of the pages to come, up to the end of the story.
    local display = ui.readingprofile and ui.readingprofile.display
    if display and display.predictor then
        local units, pages = display.predictor:ahead(page, back or page_count + 1)
        live.ahead = { units = units, screens = math.min(live.screens_left, pages / at_once) }
    end
    local starts = {}
    for _i, start in ipairs(toc and toc:getTocTicksFlattened(true) or {}) do
        if start >= story and start < (back or math.huge) then starts[#starts + 1] = start end
    end
    if #starts >= 2 then
        live.chapter_pages, live.chapter_no = sizes(starts, back and back - 1 or page_count), number_at(starts, page)
        local size = live.chapter_pages[live.chapter_no]
        if size and size > 0 then live.chapter_share = (page - starts[live.chapter_no]) / size end
        local parts = toc:getTocTicks(1)
        -- Without entries at this depth KOReader gives nothing, or all depths.
        if type(parts) == "table" and type(parts[1]) == "number" then
            local own = {}
            for _i, start in ipairs(parts) do if start >= story then own[#own + 1] = start end end
            live.part_pages, live.part_no = sizes(own, page_count), number_at(own, page)
        end
    end
    return live
end

-- The time of the day in so many seconds, in minutes. Nobody finishes at 9:43: to five
-- minutes, unless it is soon.
function profile.at(seconds)
    local ts, offset = recorder.wall()
    local step = seconds >= 600 and 5 or 1
    return math.floor(((ts + seconds) / 60 + offset) / step + .5) * step % 1440
end

function profile.read(ui, is_day_later)
    local history, why = recorder.profile(not is_day_later)
    if not history then return nil, why end
    -- own: this device alone. What lies ahead is worked out from that.
    local own, snap = history.snap, history.all or history.snap
    local ts, offset = recorder.wall()
    local data = { snap = snap, own = own, kept = history.kept, speeds = history.speeds, book_id = history.book_id,
        now_ts = ts, offset = offset, env = profile.env(), parts = { recording = history.is_recording } }
    if history.book_id and own.books[history.book_id] and ui.document then
        local parts = data.parts
        data.live = profile.live(ui, history.book_id)
        parts.left = finish.left(data.live, own, history.predict)
        if not is_day_later then profile.add_day(data) end
    end
    data.new_book, data.history = history.new_book, history
    if not is_day_later then profile.add_fit(data, ui) end
    return profile.add_texts(data)
end

function profile.add_day(data)
    local parts = data.parts
    if not parts.left then return end
    parts.day, parts.day_why = finish.day(data.own, data.book_id, parts.left.units_left, C)
end

-- Where the book is open, 0 to 1.
function profile.place(ui) return (ui:getCurrentPage() - 1) / math.max(1, ui.document:getPageCount()) end

function profile.add_fit(data, ui)
    local opening = ui.document and ui.readingprofile and ui.readingprofile.opening
    local sample = opening and opening.sampler and opening.sampler:sample()
    if not sample or not data.new_book then return end
    local ok, err = pcall(function()
        local fit = require("readingprofile_fit")
        local new = fit.is_new(data.own, data.book_id, profile.place(ui)) and data.new_book()
        if new then data.parts.fit = fit.of(data.own, sample, new.predict, new.lang, data.book_id, C) end
    end)
    if not ok then profile.report("a new book", err) end
end

function profile.load(ui)
    local data, why = profile.read(ui)
    if not data then return nil, why end
    local snap, parts = data.snap, data.parts
    parts.form = require("readingprofile_form").of(snap, C)
    parts.type, data.kept = require("readingprofile_types").of(snap, data.kept, C)
    if parts.day_why == "far" then parts.weeks = finish.weeks(parts.left, require("readingprofile_form").of(data.own, C)) end
    parts.tells = require("readingprofile_tells").of(snap, { book_id = data.book_id, speeds = data.speeds,
        adjective = parts.type and parts.type.adjective, noun = parts.type and parts.type.noun }, C)
    return data
end

-- The ways to write something that the lists use.
function profile.add_texts(data)
    local env = data.env
    function data.say(key, values, variant) return profile.text({ key, values, variant }, env) end
    function data.weekday_short(day) return phrases.weekday_short(day, env) end
    function data.clock(at_ts, at_offset)
        return phrases.clock((at_ts + 60 * (at_offset or 0)) % 86400 / 60, env)
    end
    return data
end

-- With the places where a translation may break it.
function profile.headline(item, env)
    return profile.text(item, setmetatable({ breaks = true }, { __index = env }))
end

-- What story.screens gives, as readingprofile_screen wants it.
function profile.spec(item, env)
    local function text(part) return profile.text(part, env) end
    local spec = { big = profile.headline(item.big, env), size = item.size, label = text(item.label), caption = text(item.cap),
        says = {} }
    for i, part in ipairs(item.says) do spec.says[i] = text(part) end
    if item.rows then
        spec.rows = {}
        for i, row in ipairs(item.rows) do spec.rows[i] = { text(row[1]), text(row[2]) } end
    end
    local pic = item.pic
    if not pic then return spec end
    if pic.kind == "line" then
        spec.pic = { kind = "line", from = phrases.clock(pic.from, env), to = phrases.clock(pic.to, env) }
    elseif pic.kind == "rows" then
        spec.pic = { kind = "rows", full = pic.full, rows = {} }
        for i, row in ipairs(pic.rows) do
            local label = row.label.weekday and phrases.weekday_short(row.label.weekday, env) or text(row.label)
            spec.pic.rows[i] = { label = label, gap = row.gap, unpack(row) }
        end
    else
        spec.pic = pic
    end
    return spec
end

-- The window ------------------------------------------------------------------------

--[[
    views     the way to the view in front, which is the last: { at } a screen of the story,
              { story } a single one, { spec } a list
    sheet     its drawing, a widget of readingprofile_screen
    begin     begin(data) -> the first view
    data      from profile.load; nil while the history is being read
    focus     which thing to tap has the frame, for devices with a cursor
]]
local Window = InputContainer:extend{
    name = "readingprofile_page",
    covers_fullscreen = true,
}

function Window:init()
    self.views = {}
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    local group = Device.input.group
    if Device:hasKeys() then
        self.key_events.GoBack = { { group.Back } }
        self.key_events.Forward = { { group.PgFwd }, event = "Turn", args = 1 }
        self.key_events.Backward = { { group.PgBack }, event = "Turn", args = -1 }
    end
    if Device:hasDPad() then
        local right = BD.mirroredUILayout() and -1 or 1
        self.key_events.Right = { { "Right" }, event = "Turn", args = right }
        self.key_events.Left = { { "Left" }, event = "Turn", args = -right }
        self.key_events.Down = { { "Down" }, event = "MoveFocus", args = 1 }
        self.key_events.Up = { { "Up" }, event = "MoveFocus", args = -1 }
        self.key_events.Press = { { "Press" }, event = "UseFocus" }
    end
    if Device:isTouchDevice() then
        local function range() return self.dimen end
        for name, ges in pairs({ Tap = "tap", Swipe = "swipe", MultiSwipe = "multiswipe" }) do
            self.ges_events[name] = { GestureRange:new{ ges = ges, range = range } }
        end
    end
end

-- Runs our own code. After an error the page is closed: half a page helps nobody.
function Window:try(place, fn, ...)
    local ok, result = pcall(fn, self, ...)
    if ok then return result end
    if not self.has_failed then
        self.has_failed = true
        profile.report(place, result)
        -- Not now: KOReader may be drawing.
        UIManager:nextTick(function() self:leave() end)
    end
    return nil
end

function Window:view() return self.views[#self.views] end

function Window:build()
    local view, w, h = self:view(), Screen:getWidth(), Screen:getHeight()
    if self.sheet then self.sheet:free() end
    self.sheet, self.focus = nil, nil
    self.dimen.w, self.dimen.h = w, h
    if view.at or view.story then
        local item = view.story or self.data.screens[view.at]
        local folio = view.at and { view.at, #self.data.screens }
        if item.id == "last" then
            self.sheet = screen.list(self:last_spec(item, folio), w, h)
        else
            local spec = profile.spec(item, self.data.env)
            spec.folio = folio
            self.sheet = screen.story(spec, w, h)
        end
    else
        view.spec.page = view.page
        self.sheet = screen.list(view.spec, w, h)
        view.page, view.pages = self.sheet.page, self.sheet.pages
    end
end

function Window:redraw(refresh)
    self:try("page", function()
        self:build()
        UIManager:setDirty(self, refresh or TURN_REFRESH)
    end)
end

function Window:paintTo(bb, x, y)
    self:try("drawing the page", function()
        if not self.sheet then
            bb:paintRect(x, y, self.dimen.w, self.dimen.h, Blitbuffer.COLOR_WHITE)
            return
        end
        self.sheet:paintTo(bb, x, y)
        local target = self.focus and self:targets()[self.focus]
        if target then
            local area = target.area
            bb:paintBorder(x + area.x, y + area.y, area.w, area.h, math.max(2, math.floor(self.sheet.em / 8)),
                Blitbuffer.COLOR_BLACK)
        end
    end)
end

function Window:push(view)
    self.views[#self.views + 1] = view
    self:redraw()
end

function Window:last_spec(item, folio)
    local env, actions = self.data.env, { "details", "pictures", "copy" }
    local rows = {}
    for i, row in ipairs(item.rows) do
        rows[i] = { profile.text(row[1], env), go = true, open = function() return self[actions[i]](self) end }
    end
    return { title = profile.headline(item.big, env), rows = rows, say = profile.text(item.foot, env), folio = folio }
end

function Window:details() return require("readingprofile_details").home(self.data) end

function Window:copy() return require("readingprofile_details").copy(self.data, self.actions.copy) end

-- Opening and closing -----------------------------------------------------------------

-- The first time the fonts, the words and the history have to be read, which a slow
-- device needs a second for. From then on the page is there at once.
local is_loaded = false

function Window:show()
    local wait
    if not is_loaded then
        wait = InfoMessage:new{ text = _("Opening your profile…") }
        UIManager:show(wait)
        UIManager:forceRePaint()
    end
    self:start()
    if wait then UIManager:close(wait) end
    if self.has_failed then return end
    is_loaded = true
    UIManager:show(self, OPEN_REFRESH)
end

function Window:start()
    self:try("opening the page", function()
        local why
        if self.needs_data ~= false then self.data, why = profile.load(self.ui) end
        if self.data then self.data.save_pictures = function(items) self:save_pictures(items) end end
        if self.data or self.needs_data == false then
            self.views = { self.begin(self, self.data) }
            self:build()
        elseif why == "busy" then
            self:wait()
        else
            self.has_failed = true
            profile.report("opening the page", "no history")
            UIManager:nextTick(function() self:leave() end)
            if self.no_history then self.no_history() end
        end
    end)
end

-- After something was deleted.
function Window:reload()
    self:start()
    if not self.has_failed then UIManager:setDirty(self, TURN_REFRESH) end
end

-- The history is being read again.
function Window:wait()
    local waiting = profile.add_texts({ env = profile.env() })
    self.views = { { spec = { title = waiting.say("menu.title"), rows = {}, say = waiting.say("page.busy") } } }
    self:build()
    if self.retry then UIManager:unschedule(self.retry) end
    self.retry = function()
        self.retry = nil
        self:start()
        if not self.has_failed and self.data then UIManager:setDirty(self, OPEN_REFRESH) end
    end
    UIManager:scheduleIn(RETRY_S, self.retry)
end

-- One view back, or out.
function Window:onGoBack()
    if #self.views > 1 then
        self.views[#self.views] = nil
        self:redraw()
    else
        self:leave()
    end
    return true
end

function Window:leave()
    if self.is_gone then return end
    UIManager:close(self, OPEN_REFRESH)
end

-- KOReader is about to switch the device off.
function Window:onClose()
    self:leave()
    return true
end

function Window:onCloseWidget()
    self.is_gone = true
    if self.retry then UIManager:unschedule(self.retry) end
    if self.sheet then self.sheet:free() end
    self.sheet, self.data, self.views = nil, nil, {}
end

-- Turning and tapping -------------------------------------------------------------------

function Window:onTurn(step)
    self:try("turning", function()
        local view = self:view()
        local last = view.at and #self.data.screens or view.pages or 1
        local at = (view.at or view.page or 1) + step
        if view.beside then
            local other = view.beside(step)
            if not other then return end
            self.views[#self.views] = other
        elseif at < 1 or at > last then
            return
        elseif view.at then
            view.at = at
        else
            view.page = at
        end
        self:redraw()
    end)
    return true
end

-- What can be tapped in a list, from top to bottom: { area, open }.
function Window:targets()
    local list, view, areas = {}, self:view(), self.sheet and self.sheet.areas or {}
    for _i, item in ipairs(areas.rows or {}) do
        if item.row and item.row.open then list[#list + 1] = { area = item.dimen, open = item.row.open } end
    end
    for day, area in pairs(areas.days or {}) do
        if view.days and view.days[day] then list[#list + 1] = { area = area, open = view.days[day] } end
    end
    table.sort(list, function(a, b)
        if a.area.y ~= b.area.y then return a.area.y < b.area.y end
        return a.area.x < b.area.x
    end)
    return list
end

function Window:use(target)
    self:try("a list", function()
        local view = target.open()
        if view then self:push(view) end
    end)
end

function Window:onTap(_args, ges)
    if not self.sheet then return true end
    local areas = self.sheet.areas
    if areas.close and ges.pos:intersectWith(areas.close) then return self:onGoBack() end
    for _i, target in ipairs(self:targets()) do
        if ges.pos:intersectWith(target.area) then
            self:use(target)
            return true
        end
    end
    if areas.prev and ges.pos:intersectWith(areas.prev) then return self:onTurn(-1) end
    if areas.next and ges.pos:intersectWith(areas.next) then return self:onTurn(1) end
    -- A miss between two rows shouldn't turn the page.
    for _i, item in ipairs(areas.rows or {}) do
        if ges.pos:intersectWith(item.dimen) then return true end
    end
    local at = ges.pos.x / self.dimen.w
    if BD.mirroredUILayout() then at = 1 - at end
    return self:onTurn(at < BACK_ZONE and -1 or 1)
end

function Window:onSwipe(_args, ges)
    local direction = BD.flipDirectionIfMirroredUILayout(ges.direction)
    if direction == "west" then return self:onTurn(1) end
    if direction == "east" then return self:onTurn(-1) end
    if direction == "south" then return self:onGoBack() end
    -- Across: KOReader takes a screenshot of a long one.
    return direction == "north"
end

function Window:onMultiSwipe()
    self:leave()
    return true
end

-- In a list the cursor goes from one thing to the next, elsewhere it turns.
function Window:onMoveFocus(step)
    local count = #self:targets()
    if count == 0 then return self:onTurn(step) end
    local at = self.focus and self.focus + step or step > 0 and 1 or count
    self.focus = math.max(1, math.min(count, at))
    UIManager:setDirty(self, "ui")
    return true
end

function Window:onUseFocus()
    local target = self.focus and self:targets()[self.focus]
    if target then self:use(target) end
    return true
end

-- Rotation ------------------------------------------------------------------------------

-- The book or the file browser below has to turn, too, and this window keeps the
-- event from it.
function Window:onSetRotationMode(mode)
    if mode == nil or mode == Screen:getRotationMode() then return true end
    local below = self.ui.view or self.ui
    if below.onSetRotationMode then below:onSetRotationMode(mode) else Screen:setRotationMode(mode) end
    self:redraw("full")
    return true
end

function Window:onScreenResize()
    if self.sheet then self:redraw("full") end
end

-- Pictures --------------------------------------------------------------------------------

local function picture_folder()
    local folder = G_reader_settings:readSetting("screenshot_dir")
    if not folder or not util.makePath(folder) then
        folder = DataStorage:getFullDataDir() .. "/screenshots"
        util.makePath(folder)
    end
    return (folder:gsub("/$", ""))
end

-- One story screen as a file, in a buffer of its own: neither night mode nor another
-- window gets into it.
function Window:save_picture(item, path)
    local spec = profile.spec(item, profile.env(true))
    spec.no_close = true
    local w, h = Screen:getWidth(), Screen:getHeight()
    local sheet = screen.story(spec, w, h)
    local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
    local ok, err = pcall(function()
        sheet:paintTo(bb, 0, 0)
        bb:writePNG(path)
    end)
    bb:free()
    sheet:free()
    if not ok then error(err, 0) end
    return (lfs.attributes(path, "size") or 0) > 0
end

-- One after the other, with time for KOReader in between: each takes a moment.
function Window:save_pictures(items)
    if self.is_saving then return end
    self.is_saving = true
    local folder, name = picture_folder(), os.date("reading-profile_%Y-%m-%d_%H%M%S_")
    local wait = InfoMessage:new{ text = _("Saving the pictures…"), dismissable = false }
    UIManager:show(wait)
    local at, saved = 0, 0
    local function step()
        at = at + 1
        if self.is_gone or not items[at] then
            self.is_saving = false
            UIManager:close(wait)
            if self.is_gone then return end
            local text = saved == #items
                and T(_.ngettext("The picture was saved in:\n\n%2", "%1 pictures were saved in:\n\n%2", saved), saved,
                    BD.dirpath(folder))
                or _("The pictures couldn't be saved. Is there enough free space?")
            UIManager:show(InfoMessage:new{ text = text })
            return
        end
        local ok, is_there = pcall(self.save_picture, self, items[at], folder .. "/" .. name .. at .. ".png")
        if ok and is_there then
            saved = saved + 1
        else
            if not ok then profile.report("a picture", is_there) end
            items = { nil }
            saved = -1
        end
        UIManager:scheduleIn(0.05, step)
    end
    UIManager:scheduleIn(0.1, step)
end

function Window:pictures()
    local items = {}
    for _i, item in ipairs(self.data.screens) do
        if item.id ~= "more" and item.id ~= "last" then items[#items + 1] = item end
    end
    self:save_pictures(items)
end

-- Ways in --------------------------------------------------------------------------------------

function profile.open(ui, actions)
    local window = Window:new{ ui = ui, actions = actions or {}, no_history = actions and actions.no_history }
    window.begin = function(self, data)
        local memory
        data.screens, memory = require("readingprofile_story").screens(data.snap, data.parts, data.live, data.kept, C)
        -- What was said today, once it can be seen.
        UIManager:tickAfterNext(function()
            if self.is_gone or self.has_failed then return end
            local ok, err = pcall(recorder.keep, memory)
            if not ok then profile.report("remembering", err) end
        end)
        return { at = 1 }
    end
    window:show()
    return window
end

function profile.recorded(ui)
    local window = Window:new{ ui = ui, needs_data = false }
    window.begin = function()
        return require("readingprofile_details").recorded(profile.add_texts({ env = profile.env() }))
    end
    window:show()
    return window
end

-- One book, open or not. file: nil for the open one, or the last one.
function profile.open_book(ui, file, actions)
    local window = Window:new{ ui = ui, no_history = actions.no_history }
    window.begin = function(self, data)
        local details = require("readingprofile_details")
        if file or not data.book_id then
            local other = require("readingprofile_other")
            if file then data.other = other.of(file, data.history) else file, data.other = other.last(data.history) end
        end
        local id = data.other and data.other.id or not file and data.book_id
        if id and data.snap.books[id] then return details.book(data, id) end
        return { spec = { title = data.say("menu.title"), rows = {}, say = data.say("details.nothing") } }
    end
    window:show()
    return window
end

function profile.last_day(ui, actions)
    local window = Window:new{ ui = ui, no_history = actions.no_history }
    window.begin = function(_self, data) return require("readingprofile_details").last_day(data) end
    window:show()
    return window
end

function profile.choose_book(ui, title, pick, no_history)
    local window = Window:new{ ui = ui, no_history = no_history }
    window.begin = function(self, data)
        return require("readingprofile_details").books(data, title, function(id) pick(id, data.own.books[id], self) end)
    end
    window:show()
    return window
end

return profile
