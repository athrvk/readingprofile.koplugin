-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
One line of our own on the page: "13 min left in chapter", in the book's bottom
margin, right under the text. Drawn with every page as a view module of KOReader.

    l = line.new(ui, tell, before)    one per open document. tell(event) is called when the
                               page has been drawn: "drawn". before() is called each time
                               before it is: it may set the text
    l:set(text, align)         text nil: nothing. Draws nothing by itself
    l:set_more(text, more, align)
                               text with more words after it, if they fit in letters as
                               large as without them; else only text
    l:where() -> place | nil, why
                               where it goes on the page in view, worked out anew:
                               { dimen, cut, ... }. why: "room", "kind" (a PDF),
                               "scroll" or "text"
    l:redraw(only_if_moved)    asks for a refresh of the line and nothing else
    l:free()                   takes it away from KOReader

It only uses room that is there: no margin is changed, nothing is laid out again, and
KOReader's status bar is only asked how high it is.
]]

local BD = require("ui/bidi")
local Device = require("device")
local Geom = require("ui/geometry")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local style = require("readingprofile_style")

local Screen = Device.screen

local MODULE = "readingprofile_line"
-- In em. The smaller ones for a narrow margin or a long text.
local SIZES = { .9, .84, .78 }
-- Of the size of the letters: the room they need with a little air, and where the
-- ink of a line with an "h" and a "p" begins above the baseline, and its height.
local NEED, ASCENT, INK = 1.12, .74, .96

local line = {}

--[[
Where the line fits under the text. All in pixels.
    a = { h, margin, own, bar, px }
        h       height of the screen
        margin  from the text to the end of the screen, as the document has it
        own     the part of it that the reader has set
        bar     height of KOReader's bar, 0 if it can't be seen
        px      size of the letters
-> top, height of the strip in which it is centered; nil if there is no room
The reader's own margin comes first: there the line stays when the bar comes or goes.
]]
function line.strip(a)
    local need, room = math.ceil(NEED * a.px), a.margin - a.bar
    local height = a.own >= need and a.own <= room and a.own or room
    if height < need then return nil end
    return a.h - a.margin, height
end

--[[
From where to where the text goes on the page that the line is for.
    a = { w, left, right, offset|nil, is_alone }     margins, and with two pages side
        by side how far the right one's text is from the left one's. is_alone: the last
        page of the book has nothing on its right
-> x, width
In the middle means of the left page: there KOReader's page number is, and the time
left counts from its first word.
]]
function line.column(a, align)
    local offset = a.offset or 0
    return a.left + (align == "right" and not a.is_alone and offset or 0), a.w - a.left - a.right - offset
end

-- Pixels around the line that are drawn anew with it.
local OUT = 2

local Line = {}
Line.__index = Line

function line.new(ui, tell, before)
    local self = setmetatable({ ui = ui, tell = tell, before = before }, Line)
    if ui.view.registerViewModule then
        ui.view:registerViewModule(MODULE, { paintTo = function(_module, bb, x, y)
            local ok, err = pcall(self.paint, self, bb, x, y)
            if ok then return end
            -- Not once for every page.
            if not self.has_failed then
                logger.warn("ReadingProfile: problem in the line", tostring(err):match("[%w_]+%.lua:%d+") or "")
            end
            self.has_failed, self.text = true, nil
        end })
    end
    return self
end

function Line:set(text, align)
    if text ~= self.text then self.family = nil end
    self.text, self.align = not self.has_failed and text or nil, align
end

-- Whether more would be drawn whole, and as large as text.
function Line:has_room(text, more)
    local old_text, family = self.text, self.family
    self:set(text, self.align)
    local plain = self:where()
    self:set(more, self.align)
    local place = self:where()
    self.text, self.family = old_text, family
    return plain ~= nil and place ~= nil and not place.cut and place.px == plain.px
end

function Line:set_more(text, more, align)
    self:set(text, align)
    local plain = self:where()
    if not plain or plain.cut then return end
    self:set(more, align)
    local place = self:where()
    if not place or place.cut or place.px ~= plain.px then self:set(text, align) end
end

function Line:widget(px, width)
    self.family = self.family or style.family({}, { self.text })
    return TextWidget:new{ text = BD.auto(self.text), face = style.face(self.family, "small", px), max_width = width }
end

function Line:where()
    if not self.text then return nil, "text" end
    local ui = self.ui
    local view, doc = ui.view, ui.document
    if not ui.rolling or not doc.getPageMargins then return nil, "kind" end
    if view.view_mode ~= "page" then return nil, "scroll" end

    local w, h = Screen:getWidth(), Screen:getHeight()
    local margins, offset, is_alone = doc:getPageMargins(), nil, false
    if doc:getVisiblePageCount() > 1 then
        -- These are the pages as crengine counts them.
        local on_right = doc:getCurrentPage(true) + 1
        is_alone = on_right > doc:getPageCount(true)
        if is_alone then on_right = on_right - 2 end
        offset = on_right > 0 and doc:getPageOffsetX(on_right) or nil
    end
    local x, width = line.column({ w = w, left = margins.left, right = margins.right, offset = offset,
        is_alone = is_alone }, self.align)
    if width <= 0 then return nil, "room" end
    local bar = view.footer_visible and view.footer and view.footer:getHeight() or 0
    local em, own = style.em(w, h), Screen:scaleBySize(doc.configurable.b_page_margin or 0)

    local place
    for _i, size in ipairs(SIZES) do
        local px = math.floor(size * em + .5)
        local top, height = line.strip({ h = h, margin = margins.bottom, own = own, bar = bar, px = px })
        if top then
            local widget = self:widget(px)
            local text_w = widget:getSize().w
            local is_cut = text_w > width
            if is_cut then
                widget:free()
                widget = self:widget(px, width)
                text_w = widget:getSize().w
            end
            local ink = math.floor(INK * px)
            local y = top + math.floor((height - ink) / 2) - widget:getBaseline() + math.floor(ASCENT * px)
            local at = x
            if self.align == "right" then at = x + width - text_w end
            if self.align == "center" then at = x + math.floor((width - text_w) / 2) end
            place = { dimen = Geom:new{ x = at, y = y, w = text_w, h = widget:getSize().h }, px = px, cut = is_cut,
                top = top, height = height, max_width = is_cut and width or nil }
            widget:free()
            if not is_cut then break end
        end
    end
    if place then return place end
    return nil, "room"
end

function Line:paint(bb, x, y)
    if self.before then self.before() end
    local place = self:where()
    self.drawn = place and place.dimen or nil
    if place then
        local widget = self:widget(place.px, place.max_width)
        widget:paintTo(bb, x + place.dimen.x, y + place.dimen.y)
        widget:free()
    end
    self.tell("drawn")
end

-- Draws only the line, over the picture that the document still has of this page. False if
-- there is more to it: then KOReader has to draw the page.
function Line:paint_alone(area)
    local view, doc = self.ui.view, self.ui.document
    local buffer, screen = doc.buffer, Screen.bb
    if self.has_failed or view.dialog ~= UIManager:getTopmostVisibleWidget() or UIManager._dirty[view.dialog]
            or not buffer or buffer:getWidth() ~= screen:getWidth() or buffer:getHeight() ~= screen:getHeight() then
        return false
    end
    -- Another plugin may draw anywhere, and so may a patch around KOReader's own drawing.
    if not debug.getinfo(view.paintTo, "S").source:find("readerview.lua", 1, true) then return false end
    for name in pairs(view.view_modules or {}) do
        if not tostring(name):find("^readingprofile") then return false end
    end
    -- Nothing of KOReader's may be in there, such as its bar.
    local bar = view.footer_visible and view.footer and view.footer:getHeight() or 0
    local x, y = math.max(0, area.x), math.max(0, area.y)
    local right, bottom = math.min(screen:getWidth(), area.x + area.w), area.y + area.h
    if bottom > screen:getHeight() - bar then return false end
    screen:blitFrom(buffer, x, y, x, y, right - x, bottom - y)
    self:paint(screen, 0, 0)
    return true
end

function Line:redraw(only_if_moved)
    local place = self:where()
    local old, new = self.drawn, place and place.dimen
    if not old and not new or only_if_moved and old and new and old == new then return end
    local area = old and new and old:combine(new) or (old or new):copy()
    -- A letter may reach a little out of its box.
    area.x, area.y, area.w, area.h = area.x - OUT, area.y - OUT, area.w + 2 * OUT, area.h + 2 * OUT
    UIManager:setDirty(not self:paint_alone(area) and self.ui.view.dialog or nil, "ui", area)
end

function Line:free()
    local modules = self.ui.view.view_modules
    if modules then modules[MODULE] = nil end
end

return line
