-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
What a tap and a long press on the line under the text open: a small card right above it.

    card.touch(d, ui)      from now on the line can be touched. d: the Display
    card.show(d, name)     "road": what lies ahead; "until": where to stop. False if there is
                           nothing to say

Only the words of the line and a little around them can be touched. What the reader has set
for a corner of the screen comes first, and so does all that KOReader does elsewhere at the
bottom. Any touch or key closes the card.
]]

local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")
local eta = require("readingprofile_eta")
local goal = require("readingprofile_goal")
local phrases = require("readingprofile_phrases")

local Screen = Device.screen

-- In sizes of the letters of the line.
local AROUND = .8
-- The parts of the screen that KOReader's gestures plugin calls corners.
local CORNERS = {
    tap = { { "tap_left_bottom_corner", "DTAP_ZONE_BOTTOM_LEFT" }, { "tap_right_bottom_corner", "DTAP_ZONE_BOTTOM_RIGHT" } },
    hold = { { "hold_bottom_left_corner", "DTAP_ZONE_BOTTOM_LEFT" }, { "hold_bottom_right_corner", "DTAP_ZONE_BOTTOM_RIGHT" } },
}

local card = {}

-- The window -------------------------------------------------------------------------

local Card = InputContainer:extend{ name = "readingprofile_card" }

function Card:init()
    self.dimen = self.sheet.dimen
    if Device:isTouchDevice() then
        local all = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
        self.ges_events = {}
        for _i, ges in ipairs({ "tap", "hold", "swipe", "pan_release", "two_finger_tap" }) do
            self.ges_events["Touch" .. ges] = { GestureRange:new{ ges = ges, range = all }, event = "Touch" }
        end
    end
end

function Card:paintTo(bb, x, y)
    if self.sheet then self.sheet:paintTo(bb, x, y) end
end

function Card:onShow() UIManager:setDirty(self, "ui", self.dimen) end

function Card:leave()
    if self.sheet then UIManager:close(self) end
    return true
end

function Card:onTouch(_args, ges)
    local chosen
    for _i, row in ipairs(ges.ges == "tap" and self.sheet.areas.rows or {}) do
        if self.choose and row.dimen:contains(ges.pos) then chosen = row.index end
    end
    self:leave()
    if chosen then self.choose(chosen) end
    return true
end

function Card:onCloseWidget()
    if self.sheet then self.sheet:free() end
    self.sheet = nil
    UIManager:setDirty(nil, "ui", self.dimen)
end

for _i, event in ipairs({ "KeyPress", "Suspend", "CloseDocument", "SetRotationMode", "ScreenResize", "SetDimensions" }) do
    Card["on" .. event] = function(self)
        self:leave()
        return event == "KeyPress" or nil
    end
end

-- What it says ------------------------------------------------------------------------

local function writer()
    local profile = require("readingprofile_profile")
    local env = profile.env()
    local function say(key, values) return profile.text({ key, values }, env) end
    local at = profile.at
    -- As the line says it.
    local function short(left)
        local line = eta.chapter_line({ mid_s = left.s or left.mid_s, low_s = left.low_s, high_s = left.high_s })
        return phrases.short(60 * (line.minutes or 1), env)
    end
    local function clock(seconds) return phrases.clock(at(seconds), env) end
    return { say = say, at = at, short = short, clock = clock, profile = profile }
end

-- When the evening usually ends, and whether the chapter fits before it.
local function add_tonight(spec, data, left_s, write)
    local plan = require("readingprofile_tonight").of(data.own, { ts = data.now_ts, utc_offset_min = data.offset }, left_s)
    if not plan then return end
    local say, rows = write.say, spec.rows
    rows[#rows + 1] = { say("road.usual_stop"), say("road.around", { at = math.floor(plan.at / 5 + .5) * 5 % 1440 }) }
    if plan.fits then rows[#rows + 1] = { say("road.this_chapter"), say("road.fits") } end
end

-- When the book will be finished, as the strip says it when a book is opened.
local function book_end(data, write)
    local left = data.parts.left
    if not left then return nil end
    local line = require("readingprofile_finish").opening(data.live, data.own, left, data.parts.day,
        { ts = data.now_ts, utc_offset_min = data.offset })
    if line and (line.key == "around" or line.key == "weekend") then return write.say("details.around", { day = line.values.day }) end
    if line and (line.key == "today" or line.key == "tonight") then return write.say("road.today") end
    return write.say("details.about", { left_s = left.left_s })
end

-- The way through the chapter: how far it is read, and one place on it.
local function ribbon(d, now, found, write)
    local doc, toc = d.ui.document, d.ui.toc
    local page = now.page
    local first = toc:isChapterStart(page) and page or toc:getPreviousChapter(page) or 1
    local last = found.chapter.page + 1
    if last - first < 2 then return nil end
    local function share(at) return math.max(0, math.min(1, (at - first) / (last - first))) end
    local place, seconds = d.goal, nil
    if place and place.page and place.page >= page and place.page + 1 < last then
        local line = goal.line(d, now, { mid_s = found.chapter.s })
        seconds = line and line.minutes and line.minutes * 60
    else
        place = found.stop
        seconds = place and place.s
    end
    local here = page + doc:getVisiblePageNumberCount() - 1
    return { done = share(page), to = write.short(found.chapter),
        mark = seconds and place.page > here and share(place.page + (place.share or 1)) or nil,
        label = seconds and write.short({ s = seconds }) }
end

local function road(d, ui, now, facts, left)
    local write = writer()
    local say, at = write.say, write.at
    local found = goal.ahead(d, now, facts)
    local spec = { rows = {}, big = say(left.is_book and "road.finish_book" or d.is_part and "road.finish_part" or "road.finish",
        { at = at(facts.mid_s) }) }
    if not left.is_book then
        spec.ribbon = ribbon(d, now, found, write)
        if found.next and not d.is_part then
            local length_s = math.max(60, found.next.s - facts.mid_s)
            spec.rows[1] = { say("road.next"), say("details.about", { left_s = length_s }) }
        end
    end
    local ok, err = pcall(function()
        local data = write.profile.read(ui)
        if not data then return end
        local text = book_end(data, write)
        if text then spec.rows[#spec.rows + 1] = { say("details.book"), text } end
        add_tonight(spec, data, not left.is_book and not d.is_part and facts.mid_s or nil, write)
    end)
    if not ok then write.profile.report("the card", err) end
    return spec
end

local ORDER = { "stop", "chapter", "next", "minutes" }

local function until_where(d, now, facts, left)
    local write = writer()
    local say = write.say
    local found = goal.ahead(d, now, facts)
    local spec, places = { big = say("until.title"), rows = {} }, {}
    for _i, kind in ipairs(ORDER) do
        local place = found[kind]
        if place and not (kind == "next" and d.is_part) then
            local value = write.clock(place.s)
            if kind ~= "minutes" then value = write.short(place) .. " · " .. value end
            local key = kind == "chapter" and left.is_book and "until.book"
                or kind == "chapter" and d.is_part and "until.part" or "until." .. kind
            spec.rows[#spec.rows + 1] = { say(key), value, is_on = d.goal ~= nil and d.goal.kind == kind }
            places[#places + 1] = place
        end
    end
    if d.goal then spec.rows[#spec.rows + 1] = { say("until.none") } end
    return spec, function(index) d.recorder:tell("set_goal", places[index]) end
end

function card.show(d, name)
    local now = d.recorder:now()
    if not now or not now.model or now.is_scrolling or not d.page_line then return false end
    local place = d.page_line:where()
    local facts, left, learning = d:estimate(now)
    if not place or not facts or learning or d.line.key == "front" then return false end
    local spec, choose
    if name == "until" then spec, choose = until_where(d, now, facts, left) else spec = road(d, d.ui, now, facts, left) end
    spec.bottom = Screen:getHeight() - place.top
    local sheet = require("readingprofile_screen").card(spec, Screen:getWidth(), Screen:getHeight())
    UIManager:show(Card:new{ sheet = sheet, choose = choose })
    return true
end

-- Touching the line -----------------------------------------------------------------------

function card.wants_touch()
    local saved = G_reader_settings:readSetting("readingprofile")
    return type(saved) ~= "table" or saved.touch ~= false
end

local function is_in_used_corner(ui, ges)
    local gestures = ui.gestures and ui.gestures.gestures
    for _i, corner in ipairs(gestures and CORNERS[ges.ges] or {}) do
        local zone = gestures[corner[1]] and G_defaults:readSetting(corner[2])
        if zone and ges.pos.x >= zone.x * Screen:getWidth() and ges.pos.x < (zone.x + zone.w) * Screen:getWidth()
                and ges.pos.y >= zone.y * Screen:getHeight() then return true end
    end
    return false
end

local function is_on_line(d, ges)
    local place = d.page_line and d.page_line.text and d.page_line:where()
    if not place then return false end
    local around = AROUND * place.px
    return ges.pos.x >= place.dimen.x - around and ges.pos.x < place.dimen.x + place.dimen.w + around
        and ges.pos.y >= place.top and ges.pos.y < place.top + place.height
end

function card.touch(d, ui)
    if not Device:isTouchDevice() then return end
    local function zone(ges_name, name, overrides)
        return { id = "readingprofile_" .. ges_name, ges = ges_name, overrides = overrides,
            screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
            handler = function(ges)
                local ok, is_ours = pcall(function()
                    if not card.wants_touch() or not is_on_line(d, ges) or is_in_used_corner(ui, ges) then return false end
                    if card.show(d, name) then return true end
                    -- Too early for a card: it says so.
                    return ui.readingprofile ~= nil and ui.readingprofile:onShowReadingTimeLeft()
                end)
                if ok then return is_ours or false end
                require("readingprofile_profile").report("the card", is_ours)
                return false
            end }
    end
    ui:registerTouchZones({
        zone("tap", "road", { "readerfooter_tap", "readerconfigmenu_tap", "readerconfigmenu_ext_tap",
            "readerhighlight_tap", "tap_forward", "tap_backward" }),
        zone("hold", "until", { "readerfooter_hold", "readerhighlight_hold" }),
    })
end

return card
