-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Draws the profile: story screens, list screens and the band shown on opening a
book. Every one is made from a plain table and returned as a widget. They say
where things are; turning pages, taps and menus are the caller's.

    screen.story(spec, w, h)     one page of the story
    screen.list(spec, w, h)      a page of rows, or a month
    screen.band(spec, w, h)      a strip over the bottom of the book's page
    screen.card(spec, w, h)      a small one in a frame, above the line under the text
    screen.box                   the same as screen.band

w, h: the size to draw for; without them, the screen's. All texts come ready for
the reader: translated, with dates and times. A number and the word after it are
kept on one line; for anything else, put a no-break space.

Story spec
    big       the headline, at most 3 lines
    size      "num" for one large number; "mid", for a date or a time left, looks like "big"
    label     a line above the headline
    says      up to two sentences: { s1, s2 }
    rows      { { left, right }, ... } below them
    caption   a line under the picture
    pic       { kind = "rows", full = minutes, rows = { { label = "Tue", 19, 22 }, ... } }
                  a line per day (or part of the day), a mark per number. `full` is
                  the number that fills a line: the same on every screen of a reader.
                  A row with gap = true stands a little apart from the one above
              { kind = "book", marks = { 13, 8, ... }, done = 21, part = .4 }
                  a mark per chapter, 80 at most to look well (160 still fit):
                  `done` ones black, the next one for `part`
              { kind = "line", from = "9:40 pm", to = "11:28 pm" }
              { kind = "beat", parts = { 1.2, false, .9, ... } }
                  a bar per part, up from a thin line if above 1, down if below; none
                  for false
    folio     { n, of }
    no_close  true leaves out the "×" and the folio's arrows, for a saved picture

List spec
    title     at most 2 lines
    rows      { label, value = , sub = , go = true }, "gap", or
              { text, kind = "head" | "text" } for a heading and a paragraph
    even      true if there may be hundreds of rows: each label gets one line and all
              rows the same height, so only those of this page are worked out
    month     { heads = 7 names, first = 1..7, days = 31, marks = { [6] = 62 }, full = 108 }
              drawn above the rows
    say       a sentence after the last row
    foot      a note at the bottom of each page
    page      which page to draw, if the rows need more than one
    folio, no_close

Band spec
    big, say, bottom = height of the status bar under it

Card spec
    big       the headline
    ribbon    { done, to, mark, label }: a bar, black up to `done`, with `to` at its end and a
              tick with its label at `mark`; both from 0 to 1
    rows      { label, value | nil, is_on = true for the one that is chosen }, ...
    bottom    how far its lower edge is from that of the screen

The widget has
    dimen     what it covers. The caller shows it at 0, 0 in any case
    areas     close, prev, next: Geom; rows = { { dimen, row = , index = } }; days = { [d] = Geom }
              where there is something to tap; no two overlap. A tap beside them turns
              the page, if the caller likes
    page, pages      lists only
    family    the fonts used, see readingprofile_style.lua
    dropped   what had to go: { "second", "cut", "picture", ... }

When a text is long, in this order: the headline
goes down two sizes; the picture loses height, to half; the second sentence goes;
the first is cut. The folio is never covered.
]]

local BD = require("ui/bidi")
local Blitbuffer = require("ffi/blitbuffer")
local Geom = require("ui/geometry")
local TextWidget = require("ui/widget/textwidget")
local Widget = require("ui/widget/widget")
local Screen = require("device").screen
local _ = require("readingprofile_l10n")
local T = require("ffi/util").template
local style = require("readingprofile_style")

local floor, max, min = math.floor, math.max, math.min

local BLACK, UNREAD = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY
local SIZE, MARK = style.size, style.mark

-- In em: the margins, and where things are on an upright screen of the usual
-- shape, 54.9 em high.
local SIDE, TOP, BOTTOM = 3.8, 4.2, 3
local HEADLINE_Y, USUAL_HEIGHT = 25.8, 54.93
local PIC_GAP = 2.2
-- Lying down, picture and headline begin here.
local WIDE_Y = 8.2
local WIDE_LEFT, WIDE_GAP = .45, 3
-- A sentence longer than this is hard to follow.
local MAX_MEASURE = 40
local MAX_SAY_LINES = 4
-- German and Russian are a third longer. Rather more lines than a sentence less, if the
-- page has the room anyway.
local MOST_SAY_LINES = 6
-- The card above the line: its width at most, and the room around the words of a row.
local CARD_WIDTH, CARD_ROW = 36, 1.7
local NOTE_LINE, SAY_LINE, ROW_LINE = 1.3, 1.42, 1.45

local function round(x) return floor(x + .5) end

-- The widget --------------------------------------------------------------------

local Sheet = Widget:extend{}

function Sheet:getSize() return self.dimen end

local function text_widget(item)
    if not item.widget then
        item.widget = TextWidget:new{
            text = item.text, face = item.face, padding = 0, fgcolor = BLACK,
            para_direction_rtl = item.direction,
        }
    end
    return item.widget
end

-- A bar with smooth round ends, on white. KOReader's own rounded rectangle cuts so
-- small a corner off at an angle. An end that isn't round is cut straight.
local function paint_bar(bb, x, y, w, h, grey, round_left, round_right)
    local r = min(floor(MARK.radius / MARK.height * h + .5), floor(h / 2), floor(w / 2))
    local color = Blitbuffer.Color8(grey)
    bb:paintRect(x, y + r, w, h - 2 * r, color)
    for i = 0, r - 1 do
        local inset = r - math.sqrt(r * r - (r - i - .5) ^ 2)
        local whole = math.ceil(inset)
        -- How much of the pixel at the edge the curve covers.
        local edge = Blitbuffer.Color8(floor(0xFF - (0xFF - grey) * (whole - inset) + .5))
        local left, right = round_left and whole or 0, round_right and whole or 0
        for _i, row in ipairs({ y + i, y + h - 1 - i }) do
            bb:paintRect(x + left, row, w - left - right, 1, color)
            if left > 0 then bb:paintRect(x + left - 1, row, 1, 1, edge) end
            if right > 0 then bb:paintRect(x + w - right, row, 1, 1, edge) end
        end
    end
end

local function paint_mark(bb, item, x, y)
    local w, h, dark = item.w, item.h, item.dark
    if dark > 0 and dark < w then
        -- Neither part so narrow that it looks like a slip.
        if w < h then dark = dark * 2 < w and 0 or w
        else dark = max(floor(h / 3), min(w - floor(h / 3), dark)) end
    end
    if dark <= 0 or dark >= w then
        paint_bar(bb, x, y, w, h, dark > 0 and BLACK.a or UNREAD.a, true, true)
    elseif item.mirrored then
        paint_bar(bb, x, y, w - dark, h, UNREAD.a, true, false)
        paint_bar(bb, x + w - dark, y, dark, h, BLACK.a, false, true)
    else
        paint_bar(bb, x, y, dark, h, BLACK.a, true, false)
        paint_bar(bb, x + dark, y, w - dark, h, UNREAD.a, false, true)
    end
end

function Sheet:paint_item(bb, item, x, y)
    if item.text then
        text_widget(item):paintTo(bb, x + item.x, y + item.glyph_y)
    elseif item.frame then
        bb:paintBorder(x + item.x, y + item.y, item.w, item.h, item.frame, BLACK, item.radius)
    elseif item.mark then
        paint_mark(bb, item, x + item.x, y + item.y)
    else
        bb:paintRect(x + item.x, y + item.y, item.w, item.h, BLACK)
    end
end

function Sheet:paintTo(bb, x, y)
    local area = self.dimen
    bb:paintRect(x + area.x, y + area.y, area.w, area.h, Blitbuffer.COLOR_WHITE)
    for _i, item in ipairs(self.items) do self:paint_item(bb, item, x, y) end
end

function Sheet:free()
    for _i, item in ipairs(self.items) do
        if item.widget then
            item.widget:free()
            item.widget = nil
        end
    end
end

function Sheet:onCloseWidget() self:free() end

-- Making one ----------------------------------------------------------------------

-- A plan collects what will be drawn, left to right as in English. finish() turns
-- it round for interfaces that run from right to left.
local Plan = {}
Plan.__index = Plan

local function new_plan(spec, w, h, big, small)
    local plan = setmetatable({
        w = w or Screen:getWidth(), h = h or Screen:getHeight(),
        items = {}, areas = {}, dropped = {}, spec = spec,
    }, Plan)
    plan.em = style.em(plan.w, plan.h)
    plan.wide = plan.w > plan.h
    plan.family = style.family(big, small)
    -- KOReader's fonts have taller letters than ours, some scripts even more.
    local fonts = style.families[plan.family]
    plan.loose = { big = fonts.big == "own" and 1 or 1.2, small = fonts.small == "own" and 1 or 1.1 }
    return plan
end

-- On a very large screen the page is smaller than the screen and in its middle.
function Plan:centre()
    local share = self.em * style.SHORT_SIDE / min(self.w, self.h)
    self.full_w, self.full_h = self.w, self.h
    self.w, self.h = round(self.w * share), round(self.h * share)
    self.margin_x, self.margin_y = floor((self.full_w - self.w) / 2), floor((self.full_h - self.h) / 2)
end

function Plan:px(ems) return round(ems * self.em) end

function Plan:face(voice, ems) return style.face(self.family, voice, ems * self.em) end

function Plan:drop(what) self.dropped[#self.dropped + 1] = what end

-- A text broken into lines but not placed yet.
function Plan:block(text, voice, ems, line, width, options)
    local face = self:face(voice, ems)
    local block = style.lines(text, face, width, options)
    block.face = face
    block.line = round(ems * self.em * line * self.loose[voice])
    block.height = #block * block.line
    return block
end

-- Places a block and returns the y below it. As in a browser, a line's letters sit
-- in the middle of its height, whether that is more or less than the font's own.
function Plan:put(block, x, y, right_edge)
    for i = 1, #block do
        local item = { text = block[i], face = block.face, x = round(x), y = round(y + (i - 1) * block.line),
            h = block.line, direction = block.direction }
        local size = text_widget(item):getSize()
        item.w = size.w
        item.glyph_y = round(item.y + (block.line - size.h) / 2)
        if right_edge then item.x = round(right_edge - size.w) end
        self.items[#self.items + 1] = item
    end
    return y + block.height
end

-- A sign that has a direction. "‹" would be turned round by the text engine in a
-- right-to-left text, so it is always set as left-to-right, and chosen here.
function Plan:arrow(forward, ems, voice, line)
    local block = self:block(forward ~= self:mirrored() and "›" or "‹", voice or "small", ems, line or NOTE_LINE, self.w)
    block.direction = false
    return block
end

function Plan:mirrored() return BD.mirroredUILayout() end

function Plan:mark(x, y, w, dark)
    local h = self:px(MARK.height)
    self.items[#self.items + 1] = { mark = true, x = round(x), y = round(y), w = max(h, round(w)), h = h,
        dark = dark and round(dark) or max(h, round(w)) }
end

function Plan:area(x, y, w, h)
    -- Edges are rounded, not sizes: neighbours never share a pixel.
    local left, top = round(x), round(y)
    return Geom:new{ x = left, y = top, w = round(x + w) - left, h = round(y + h) - top }
end

-- Calls `change` with every area.
function Plan:each_area(change)
    for name, area in pairs(self.areas) do
        if name == "rows" then
            for _i, row in ipairs(area) do change(row.dimen) end
        elseif name == "days" then
            for _day, day in pairs(area) do change(day) end
        else
            change(area, name)
        end
    end
end

function Plan:finish(dimen)
    dimen = dimen or Geom:new{ x = 0, y = 0, w = self.full_w, h = self.full_h }
    if self:mirrored() then
        local function flip(box) box.x = self.w - box.x - box.w end
        for _i, item in ipairs(self.items) do
            flip(item)
            item.mirrored = true
        end
        self:each_area(flip)
    end
    local dx, dy = self.margin_x or 0, self.margin_y or 0
    if dx > 0 or dy > 0 then
        for _i, item in ipairs(self.items) do
            item.x, item.y = item.x + dx, item.y + dy
            item.glyph_y = item.glyph_y and item.glyph_y + dy
        end
        self:each_area(function(area, corner)
            area.x, area.y = area.x + dx, area.y + dy
            -- What is in a corner can be tapped right into the corner.
            if corner then
                if area.x <= dx then area.x, area.w = 0, area.w + area.x
                else area.w = self.full_w - area.x end
                if area.y <= dy then area.y, area.h = 0, area.h + area.y
                else area.h = self.full_h - area.y end
            end
        end)
    end
    return Sheet:new{ dimen = dimen, items = self.items, areas = self.areas, family = self.family,
        dropped = self.dropped, page = self.page, pages = self.pages, em = self.em }
end

-- The "×" in the corner. Its area is much larger than the sign.
function Plan:close_sign()
    if self.spec.no_close then return end
    local block = self:block("×", "small", SIZE.close, 1, self.w)
    self:put(block, 0, self:px(2.2), self.w - self:px(3.3))
    self.areas.close = self:area(self.w - self:px(8), 0, self:px(8), self:px(self.wide and 4.4 or 6.5))
end

function Plan:folio_top() return self.h - self:px(BOTTOM) - self:px(SIZE.note * NOTE_LINE * self.loose.small) end

function Plan:folio(n, of)
    local y, left, right = self:folio_top(), self:px(SIDE), self.w - self:px(SIDE)
    local reach = self.h - y + self:px(.6)
    if not self.spec.no_close then
        if n > 1 then
            self:put(self:arrow(false, SIZE.note), left, y)
            self.areas.prev = self:area(0, self.h - reach, self:px(10), reach)
        end
        if n < of then
            self:put(self:arrow(true, SIZE.note), 0, y, right)
            self.areas.next = self:area(self.w - self:px(13), self.h - reach, self:px(13), reach)
        end
    end
    local text = self:block(T(_("%1 of %2"), n, of), "small", SIZE.note, NOTE_LINE, self:px(20), { max = 1 })
    self:put(text, 0, y, right - (n < of and not self.spec.no_close and self:px(1.1) or 0))
end

-- Pictures ------------------------------------------------------------------------

-- Each returns its height and a function that draws it at x, y; or nothing if it
-- can't be drawn in that height.

local pictures = {}

function pictures.rows(plan, pic, width, room)
    local note = SIZE.note * plan.em
    local gap, smallest = MARK.gap * plan.em, plan:px(MARK.height)
    local labels, widest = {}, 0
    for i, row in ipairs(pic.rows) do
        labels[i] = plan:block(row.label or "", "small", SIZE.note, 1.1, width * .4, { max = 1 })
        for _j, line in ipairs(labels[i]) do
            local item = { text = line, face = labels[i].face }
            widest = max(widest, text_widget(item):getWidth())
            item.widget:free()
        end
    end
    local column = max(5.2 * plan.em, widest + 1.3 * plan.em)
    local measure = width - column

    local full = pic.full
    if not full then
        full = 0
        for _i, row in ipairs(pic.rows) do
            local sum = 0
            for _j, amount in ipairs(row) do sum = sum + amount end
            full = max(full, sum)
        end
    end
    if full <= 0 then full = 1 end
    local scale = measure / full

    -- A row that is too long goes on below, under its own marks, as text does. The
    -- gaps are not reading: they alone must not push the longest day over the edge,
    -- so that row is drawn a little shorter.
    local lines = {}
    for i, row in ipairs(pic.rows) do
        local line = { label = labels[i], apart = row.gap and i > 1 }
        lines[#lines + 1] = line
        local sum, gaps = 0, (#row - 1) * gap
        for _j, amount in ipairs(row) do sum = sum + amount end
        local own = scale
        if sum > 0 and sum <= full and gaps < measure * .3 then own = min(scale, (measure - gaps) / sum) end
        local x = 0
        for _j, amount in ipairs(row) do
            local w = min(measure, max(smallest, amount * own))
            if x > 0 and x + w > measure + 1 then
                line, x = {}, 0
                lines[#lines + 1] = line
            end
            line[#line + 1] = { x = x, w = w }
            x = x + w + gap
        end
    end

    -- 1.96 em from line to line; closer if it must be, but no label on another.
    local count = 0
    for _i, line in ipairs(lines) do
        if line.apart then count = count + .5 end
        line.at = count
        count = count + 1
    end
    local loose = plan.loose.small
    local pitch = max(note * 1.12, min(1.96 * plan.em * loose, room / max(count, 1)))
    if count * pitch > room + 1 then return end
    return count * pitch, function(x, y)
        for _i, line in ipairs(lines) do
            local top = y + line.at * pitch
            if line.label then
                line.label.line = round(pitch)
                plan:put(line.label, x, top)
            end
            for _j, mark in ipairs(line) do
                plan:mark(x + column + mark.x, top + (pitch - smallest) / 2, mark.w)
            end
        end
    end
end

function pictures.book(plan, pic, width, room)
    local height, gap = plan:px(MARK.height), MARK.gap * plan.em
    local pitch = 1.75 * plan.em
    local longest = 0
    for _i, amount in ipairs(pic.marks) do longest = max(longest, amount) end
    if longest <= 0 then return end

    local function lay(scale)
        local lines, x = { {} }, 0
        for i, amount in ipairs(pic.marks) do
            local w = min(width, max(height, amount * scale))
            if x > 0 and x + w > width + 1 then
                lines[#lines + 1], x = {}, 0
            end
            local line = lines[#lines]
            line[#line + 1] = { x = x, w = w, index = i }
            x = x + w + gap
        end
        return lines
    end

    -- One paragraph of about this many lines, whatever the number of chapters; no
    -- mark longer than a line.
    local most = floor((room + pitch - height) / pitch)
    local wanted = min(most, plan.wide and 8 or 6)
    local scale = width / longest
    local lines = lay(scale)
    while #lines > wanted and scale * longest > height do
        scale = scale * .97
        lines = lay(scale)
    end
    if #lines > most then return end
    return (#lines - 1) * pitch + height, function(x, y)
        for i, line in ipairs(lines) do
            for _j, mark in ipairs(line) do
                local dark = mark.index <= pic.done and mark.w
                    or mark.index == pic.done + 1 and mark.w * (pic.part or 0) or 0
                plan:mark(x + mark.x, y + (i - 1) * pitch, mark.w, dark)
            end
        end
    end
end

-- What reaches the edge: twice as fast or as slow, or more if there is more.
local BEAT_HEIGHT, BEAT_LEAST_ROOM, BEAT_FULL, BEAT_BAR = 11, 6, math.log(2), .56

function pictures.beat(plan, pic, width, room)
    local height = min(room, BEAT_HEIGHT * plan.em)
    if height < BEAT_LEAST_ROOM * plan.em then return end
    local step = width / #pic.parts
    local bar, full = max(2, round(step * BEAT_BAR)), BEAT_FULL
    for _i, times in ipairs(pic.parts) do
        if times then full = max(full, math.abs(math.log(times))) end
    end
    return height, function(x, y)
        local middle, rule = y + height / 2, max(1, plan:px(.07))
        plan.items[#plan.items + 1] = { x = round(x), y = round(middle - rule / 2), w = round(width), h = rule }
        for i, times in ipairs(pic.parts) do
            if times then
                -- A bar of no height is a dot on the line.
                local up = math.log(times) / full * (height - bar) / 2
                plan.items[#plan.items + 1] = { mark = true, x = round(x + (i - .5) * step - bar / 2),
                    y = round(middle - bar / 2 - max(0, up)), w = bar, h = round(bar + math.abs(up)), dark = bar }
            end
        end
    end
end

function pictures.line(plan, pic, width, room)
    local from = plan:block(pic.from, "small", SIZE.note, NOTE_LINE, width * .48, { max = 1 })
    local to = plan:block(pic.to, "small", SIZE.note, NOTE_LINE, width * .48, { max = 1 })
    local below = 1.26 * plan.em
    local height = below + from.height
    if height > room then return end
    return height, function(x, y)
        plan:mark(x, y, width)
        plan:put(from, x, y + below)
        plan:put(to, 0, y + below, x + width)
    end
end

-- The picture with its caption.
function Plan:picture(width, room)
    local spec = self.spec
    if not spec.pic then return end
    local caption = spec.caption
        and self:block(spec.caption, "small", SIZE.note, NOTE_LINE, width, { max = 3, how = "avoid_orphan" })
    local gap = caption and 1.45 * self.em or 0
    local below = caption and caption.height + gap or 0
    local height, draw = pictures[spec.pic.kind](self, spec.pic, width, room - below)
    if not height then return end
    return { height = height + below, draw = function(x, y)
        draw(x, y)
        if caption then self:put(caption, x, y + height + gap) end
    end }
end

-- Story ---------------------------------------------------------------------------

-- Label, headline, sentences and rows, one below the other. `step` is how many
-- sizes the headline has gone down; `say_lines` how many lines the sentences get.
function Plan:words(width, step, with_second, say_lines)
    local spec, em = self.spec, self.em
    local sizes = SIZE[spec.size or "big"]
    local parts, y = {}, 0
    local function add(block, x, move)
        parts[#parts + 1] = { block = block, x = x or 0, y = y }
        if move ~= false then y = y + block.height end
    end

    if spec.label then
        add(self:block(spec.label, "small", SIZE.say, NOTE_LINE, width, { max = 1 }))
        y = y + .34 * em
    end
    -- Digits are no taller in KOReader's fonts than in ours.
    local size, line = sizes[step], spec.size == "num" and 1 / self.loose.big or 1.1
    local big = self:block(spec.big, "big", size, line, width, { how = "balance" })
    -- Rather a little smaller still than a type of reader without its last word, or
    -- a word broken in two.
    while step == #sizes and (#big > 3 and size > 2.7 or big.split and size > SIZE.say) do
        size = size * .93
        big = self:block(spec.big, "big", size, line, width, { how = "balance" })
    end
    if #big > 3 then big = self:block(spec.big, "big", size, line, width, { max = 3 }) end
    add(big)
    local was_cut = big.cut

    local says, lines = spec.says or {}, 0
    for i = 1, with_second and 2 or 1 do
        if says[i] and lines < say_lines then
            local block = self:block(says[i], "small", SIZE.say, SAY_LINE, min(width, MAX_MEASURE * em),
                { how = "avoid_orphan", max = not with_second and say_lines or nil })
            lines = lines + #block
            y = y + (i == 1 and SIZE.say or .45 * SIZE.say) * em
            add(block)
            was_cut = was_cut or block.cut
        end
    end

    if spec.rows then
        local blocks, column = {}, 0
        for i, row in ipairs(spec.rows) do
            blocks[i] = self:block(row[1], "small", SIZE.say, SAY_LINE, width * .42, { max = 2 })
            column = max(column, blocks[i].widest)
        end
        column = min(width * .45, max(min(12.24, .36 * width / em) * em, column + 1.2 * em))
        for i, row in ipairs(spec.rows) do
            local right = self:block(row[2], "small", SIZE.say, SAY_LINE, width - column, { max = 3 })
            y = y + .7 * SIZE.say * em
            add(blocks[i], 0, false)
            add(right, column, false)
            y = y + max(blocks[i].height, right.height)
        end
    end
    return { height = y, say_lines = lines, has_second = with_second and true or false, big = big, cut = was_cut, draw = function(x, top)
        for _i, part in ipairs(parts) do self:put(part.block, x + part.x, top + part.y) end
    end }
end

local function all_texts(spec)
    local big, small = { spec.big or spec.title }, {}
    for _i, name in ipairs({ "label", "caption", "foot" }) do small[#small + 1] = spec[name] end
    for _i, text in ipairs(spec.says or {}) do small[#small + 1] = text end
    for i, row in ipairs(spec.rows or {}) do
        -- Of hundreds of rows the first ones will do.
        if spec.even and i > 15 then break end
        if type(row) == "table" and row.kind == "head" then
            big[#big + 1] = row[1]
        elseif type(row) == "table" then
            small[#small + 1] = row[1]
            small[#small + 1] = row[2]
            if row.value then big[#big + 1] = row.value end
        end
    end
    if type(spec.say) == "string" then small[#small + 1] = spec.say end
    if spec.month then
        for _i, name in ipairs(spec.month.heads) do small[#small + 1] = name end
    end
    return big, small
end

function Plan:floor_y() return self:folio_top() - self.em end

--[[
Goes through the steps of P0.10 and returns the first words that fit: `room` with
the picture at its usual size, `more_room` with the picture made smaller.
]]
function Plan:fit_words(width, room, more_room)
    local has_second = self.spec.says and self.spec.says[2]
    local steps = {}
    local function all_steps(second)
        for step = 1, 3 do steps[step] = self:words(width, step, second, MAX_SAY_LINES) end
    end
    all_steps(true)
    local function fits_anyway()
        for step = 1, 3 do
            local words = steps[step]
            if words.say_lines <= MOST_SAY_LINES and words.height <= more_room and not words.cut and not words.big.split then
                return true
            end
        end
        return false
    end
    if steps[1].say_lines > MAX_SAY_LINES and not (has_second and fits_anyway()) then
        if has_second then self:drop("second") end
        has_second = nil
        all_steps(false)
    end

    local words
    for step = 1, 3 do
        local big = steps[step].big
        if steps[step].height <= room and not (big.split or big.cut or big.loose) then
            words = words or steps[step]
            -- In a narrow column, two lines in a smaller size are better than three.
            if not self.wide or #big <= 2 then
                words = steps[step]
                break
            end
        end
    end
    if not words then
        words = steps[3]
        if words.height > more_room and has_second then
            self:drop("second")
            words = self:words(width, 3, false, MAX_SAY_LINES)
        end
        for lines = MAX_SAY_LINES - 1, 1, -1 do
            if words.height <= more_room then break end
            words = self:words(width, 3, false, lines)
        end
    end
    if words.cut then self:drop("cut") end
    return words
end

local screen = {}

local function upright(plan)
    local em, left = plan.em, plan:px(SIDE)
    local width = plan.w - 2 * left
    local bottom = plan:floor_y()
    -- On a longer screen everything moves down a little.
    local top = TOP * em
    local start = HEADLINE_Y * em + max(0, plan.h - USUAL_HEIGHT * em) * .4
    -- A squarer screen has less room above the headline.
    start = min(start, bottom - 14 * em)
    local least = (top + PIC_GAP * em) + (plan.spec.pic and (start - PIC_GAP * em - top) / 2 or 0)
    local words = plan:fit_words(width, bottom - start, bottom - least)
    local y = min(start, bottom - words.height)

    if plan.spec.pic then
        -- Some scripts need taller lines, and then a picture more room: the words go down.
        local function draw_in()
            local lowest = bottom - words.height
            while true do
                local picture = plan:picture(width, y - PIC_GAP * em - top)
                if picture or y >= lowest then return picture end
                y = min(lowest, y + em)
            end
        end
        local picture = draw_in()
        if not picture and plan.spec.says and plan.spec.says[2] and words.has_second then
            plan:drop("second")
            words = plan:words(width, 3, false, MAX_SAY_LINES)
            y = min(start, bottom - words.height)
            picture = draw_in()
        end
        if picture then
            picture.draw(left, y - PIC_GAP * em - picture.height)
        else
            plan:drop("picture")
        end
    end
    words.draw(left, y)
end

local function lying(plan)
    local em, left = plan.em, plan:px(SIDE)
    local width = plan.w - 2 * left
    local bottom = plan:floor_y()
    local x, measure = left, min(width, MAX_MEASURE * em)
    local picture, pic_width
    if plan.spec.pic then
        pic_width = floor(width * WIDE_LEFT - WIDE_GAP * em / 2)
        picture = plan:picture(pic_width, bottom - TOP * em)
        if not picture then plan:drop("picture") end
    end
    if picture then
        x = left + pic_width + WIDE_GAP * em
        measure = plan.w - left - x
    end
    local words = plan:fit_words(measure, bottom - WIDE_Y * em, bottom - TOP * em)
    local y = min(WIDE_Y * em, bottom - words.height)
    words.draw(x, y)
    if picture then
        picture.draw(left, max(TOP * em, min(WIDE_Y * em + em, bottom - picture.height)))
    end
end

function screen.story(spec, w, h)
    local plan = new_plan(spec, w, h, all_texts(spec))
    plan:centre()
    plan:close_sign()
    if plan.wide then lying(plan) else upright(plan) end
    if spec.folio then plan:folio(spec.folio[1], spec.folio[2]) end
    return plan:finish()
end

-- List ----------------------------------------------------------------------------

local ROW_PAD = .84

-- A row's texts, and its height. The label may take two lines, or `lines`; the
-- value takes one.
function Plan:row(row, width, lines)
    local em = self.em
    local made = { row = row }
    if row.kind then
        local is_head = row.kind == "head"
        made.is_text = true
        made.label = is_head and self:block(row[1], "big", SIZE.row, NOTE_LINE, width, { max = 2 })
            or self:block(row[1], "small", SIZE.note, NOTE_LINE, width, { how = "avoid_orphan" })
        made.height = made.label.height + (is_head and .5 or .9) * em
        return made
    end
    local right = 0
    if row.value then
        local label = self:block(row[1], "small", SIZE.row, ROW_LINE, width, { max = 1 })
        local size, most = SIZE.row, max(width * .62, width - label.widest - 1.5 * em)
        repeat
            made.value = self:block(row.value, "big", size, ROW_LINE, most, { max = 1 })
            size = size * .93
        until not made.value.cut or size < .75 * SIZE.row
        right = made.value.widest
    elseif row.go then
        made.value = self:arrow(true, SIZE.row, "big", ROW_LINE)
        right = made.value.widest
    end
    local measure = width - (right > 0 and right + 1.5 * em or 0)
    made.label = self:block(row[1], "small", SIZE.row, ROW_LINE, measure,
        { max = lines or 2, how = "avoid_orphan" })
    made.height = max(made.label.height, made.value and made.value.height or 0)
    if row.sub then
        -- The value is beside the label only.
        made.sub = self:block(row.sub, "small", SIZE.note, NOTE_LINE, width, { max = 1 })
        made.height = made.height + made.sub.height
    end
    made.height = made.height + 2 * ROW_PAD * em
    return made
end

local function baseline(block)
    local widget = TextWidget:new{ text = "", face = block.face, padding = 0 }
    return (block.line - widget:getSize().h) / 2 + widget:getBaseline()
end

function Plan:put_row(made, x, y, width, index)
    if made.is_text then return self:put(made.label, x, y) end
    local top = y + ROW_PAD * self.em
    local below = self:put(made.label, x, top)
    if made.sub then self:put(made.sub, x, below) end
    if made.value then
        self:put(made.value, 0, top + baseline(made.label) - baseline(made.value), x + width)
    end
    -- The whole width of the screen if nothing is beside the rows.
    local area = self.wide and self:area(x - .8 * self.em, y, width + 1.6 * self.em, made.height)
        or self:area(0, y, self.w, made.height)
    local close = self.areas.close
    if close and area.y < close.h then area.y, area.h = close.h, area.y + area.h - close.h end
    self.areas.rows = self.areas.rows or {}
    table.insert(self.areas.rows, { dimen = area, row = made.row, index = index })
end

-- A month: a mark under each day someone read.
function Plan:month(month, x, y, width, room)
    local em = self.em
    local gap = .9 * em
    local cell = (width - 6 * gap) / 7
    local weeks = math.ceil((month.first - 1 + month.days) / 7)
    local text = SIZE.note * NOTE_LINE * self.loose.small * em
    local head = text + .5 * em
    local pitch = min(4.74 * em, (room - head) / weeks)
    if pitch < text + 1.1 * em then
        self:drop("month")
        return 0
    end
    local function put(what, column, top)
        self:put(self:block(what, "small", SIZE.note, NOTE_LINE, cell + gap * .8, { max = 1 }),
            x + (column - 1) * (cell + gap), top)
    end
    for i, name in ipairs(month.heads) do put(name, i, y) end
    self.areas.days = {}
    local full = max(1, month.full or 0)
    if not month.full then
        for _day, amount in pairs(month.marks) do full = max(full, amount) end
    end
    for day = 1, month.days do
        local place = month.first - 2 + day
        local column, week = place % 7 + 1, floor(place / 7)
        local top = y + head + week * pitch
        put(tostring(day), column, top)
        local left = x + (column - 1) * (cell + gap)
        local amount = month.marks[day]
        if amount and amount > 0 then
            self:mark(left, top + text + .2 * em, min(cell, cell * amount / full))
        end
        self.areas.days[day] = self:area(left - gap / 2, top - .2 * em, cell + gap, pitch)
    end
    return head + weeks * pitch
end

-- Which rows go on which page.
local function share_out(made, first_room, room)
    local pages, used = { {} }, 0
    for i, row in ipairs(made) do
        local limit = #pages == 1 and first_room or room
        if used > 0 and used + row.height > limit + 1 then
            pages[#pages + 1], used = {}, 0
        end
        local page = pages[#pages]
        if not (row.gap and used == 0) then
            page[#page + 1] = i
            used = used + row.height
        end
    end
    if #pages > 1 and #pages[#pages] == 0 then pages[#pages] = nil end
    return pages
end

function screen.list(spec, w, h)
    local plan = new_plan(spec, w, h, all_texts(spec))
    plan:centre()
    local em, left = plan.em, plan:px(SIDE)
    local width = plan.w - 2 * left
    plan:close_sign()

    -- Lying down, the title and what belongs to the whole list are on the left,
    -- the rows on the right.
    local head_width, x, y = width, left, 3.4 * em
    if plan.wide then
        head_width = floor(width * .38)
        x = left + head_width + WIDE_GAP * em
        width = plan.w - left - x
    end

    local title
    for step = 1, #SIZE.title do
        title = plan:block(spec.title, "big", SIZE.title[step], 1.15,
            plan.wide and head_width or width - 2.6 * em, { how = "balance" })
        if #title <= 2 and not title.split then break end
        if step == #SIZE.title then
            local size, room = SIZE.title[step], plan.wide and head_width or width - 2.6 * em
            local lines = { max = plan.wide and not spec.month and 3 or 2 }
            title = plan:block(spec.title, "big", size, 1.15, room, lines)
            -- A date in a narrow column: smaller rather than without its end. A book's title may be cut.
            for _i = 1, 5 do
                if not (title.cut or title.split) or not plan.wide then break end
                size = size * .93
                title = plan:block(spec.title, "big", size, 1.15, room, lines)
            end
        end
    end
    local title_y = plan.wide and TOP * em or y
    local below = plan:put(title, left, title_y) + 2.1 * em
    if not plan.wide then
        y = below
    else
        -- The title and the first line on the right stand on one line.
        local size, line = SIZE.row, ROW_LINE
        if spec.month then size, line = SIZE.note, NOTE_LINE end
        local first = { face = plan:face("small", size), line = size * line * plan.loose.small * em }
        y = max(title_y, title_y + baseline(title) - baseline(first) - (spec.month and 0 or ROW_PAD * em))
    end

    -- Beside the rows, or beside a month and below its two rows, there is room for more lines.
    local foot = spec.foot
        and plan:block(spec.foot, "small", SIZE.note, NOTE_LINE, head_width,
            { max = plan.wide and 9 or 5, how = "avoid_orphan" })
    local foot_room = foot and foot.height + em or 0
    local folio_room = plan.h - plan:folio_top() + .6 * em

    -- Sentence, month and rows that stand beside each other or below.
    local say = spec.say
        and plan:block(spec.say, "small", SIZE.say, SAY_LINE, head_width, { max = 4, how = "avoid_orphan" })
    local made = {}
    local rows_x, rows_width = x, width
    if plan.wide and spec.month then rows_x, rows_width = left, head_width end
    if spec.even then
        -- Every row as high as one that has all that any of them has.
        local tallest = { "X", value = "X" }
        for _i, row in ipairs(spec.rows) do tallest.sub = tallest.sub or row.sub and "X" end
        local height = plan:row(tallest, rows_width).height
        for i in ipairs(spec.rows) do made[i] = { waits = true, height = height } end
    else
        for i, row in ipairs(spec.rows or {}) do
            made[i] = row == "gap" and { gap = true, height = 1.5 * em } or plan:row(row, rows_width)
        end
    end
    if say and not plan.wide then
        made[#made + 1] = { say = say, height = say.height + 1.7 * em }
    end

    local function bottom(with_folio)
        local edge = plan.h - (with_folio and folio_room or plan:px(BOTTOM))
        return edge, edge - ((not plan.wide or spec.month) and foot_room or 0)
    end
    local rows_y = plan.wide and spec.month and below or y
    local month_height = 0
    local edge, limit = bottom(spec.folio)
    if spec.month then
        local rows_height = 0
        if not plan.wide then
            for _i, row in ipairs(made) do rows_height = rows_height + row.height end
        end
        month_height = plan:month(spec.month, x, y, width, (plan.wide and edge or limit) - y - rows_height)
        if not plan.wide then rows_y = y + month_height end
    end
    local pages = share_out(made, limit - rows_y, limit - rows_y)
    if #pages > 1 and not spec.folio then
        edge, limit = bottom(true)
        pages = share_out(made, limit - rows_y, limit - rows_y)
    end
    plan.pages = #pages
    plan.page = max(1, min(#pages, spec.page or 1))

    local at = rows_y
    for _i, index in ipairs(pages[plan.page]) do
        local row = made[index]
        if row.waits then
            local height = row.height
            row = plan:row(spec.rows[index], rows_width, 1)
            row.height = height
        end
        if row.say then
            plan:put(row.say, rows_x, at + 1.7 * em)
        elseif not row.gap then
            plan:put_row(row, rows_x, at, rows_width, index)
        end
        at = at + row.height
    end
    if say and plan.wide then plan:put(say, left, below) end
    if foot then plan:put(foot, left, edge - foot.height) end

    if spec.folio then
        plan:folio(spec.folio[1], spec.folio[2])
    elseif #pages > 1 then
        plan:folio(plan.page, #pages)
    end
    return plan:finish()
end

-- Band ----------------------------------------------------------------------------

function screen.band(spec, w, h)
    local plan = new_plan(spec, w, h, { spec.big }, { spec.say })
    local em, left = plan.em, plan:px(3)
    local width = plan.w - 2 * left
    local big
    for step = 1, #SIZE.band do
        big = plan:block(spec.big, "big", SIZE.band[step], 1.15, width, { how = "balance" })
        if #big == 1 then break end
    end
    if #big > 2 then
        big = plan:block(spec.big, "big", SIZE.band[#SIZE.band], 1.15, width, { max = 2 })
    end
    local say = spec.say
        and plan:block(spec.say, "small", SIZE.note, NOTE_LINE, width, { max = 2, how = "avoid_orphan" })
    local rule = max(1, plan:px(.14))
    local height = round(rule + 1.5 * em + big.height + (say and .75 * em + say.height or 0) + 1.7 * em)
    local top = plan.h - (spec.bottom or 0) - height
    plan.items[1] = { rule = true, x = 0, y = top, w = plan.w, h = rule }
    local y = plan:put(big, left, top + rule + 1.5 * em)
    if say then plan:put(say, left, y + .75 * em) end
    return plan:finish(Geom:new{ x = 0, y = top, w = plan.w, h = height })
end

-- Card ----------------------------------------------------------------------------

function screen.card(spec, w, h)
    local big_texts, small = all_texts(spec)
    if spec.ribbon then
        small[#small + 1] = spec.ribbon.to
        small[#small + 1] = spec.ribbon.label
    end
    local plan = new_plan(spec, w, h, big_texts, small)
    local em = plan.em
    local outer = min(plan.w - 2 * plan:px(1.6), plan:px(CARD_WIDTH))
    local left, inside = floor((plan.w - outer) / 2), plan:px(1.8)
    local x, width = left + inside, outer - 2 * inside
    local big
    for step = 1, #SIZE.band do
        big = plan:block(spec.big, "big", SIZE.band[step], 1.15, width, { how = "balance", max = step == #SIZE.band and 3 or nil })
        if #big == 1 then break end
    end
    -- All from the top of the card; it is moved to its place at the end.
    local y = plan:put(big, x, 1.5 * em)
    if spec.ribbon then
        local r = spec.ribbon
        y = y + 1.5 * em
        plan:mark(x, y, width, width * r.done)
        local below = y + 1.35 * em
        local to = plan:block(r.to, "small", SIZE.note, NOTE_LINE, width * .45, { max = 1 })
        plan:put(to, 0, below, x + width)
        if r.mark then
            local tick, reach = max(2, plan:px(.2)), .45 * em
            local at = x + width * r.mark
            plan.items[#plan.items + 1] = { x = round(at - tick / 2), y = round(y - reach), w = tick,
                h = round(MARK.height * em + 2 * reach) }
            local label = plan:block(r.label, "small", SIZE.note, NOTE_LINE, width * .45, { max = 1 })
            local from = max(x, min(at - label.widest / 2, x + width - to.widest - em - label.widest))
            -- Not under another place than its own.
            if at - from <= label.widest + em then plan:put(label, from, below) end
        end
        y = below + to.height
    end
    if #spec.rows > 0 then y = y + .8 * em end
    local rows = {}
    for i, row in ipairs(spec.rows) do
        local value = row[2] and plan:block(row[2], "small", SIZE.row, NOTE_LINE, width * .5, { max = 2, how = "avoid_orphan" })
        local label = plan:block(row[1], "small", SIZE.row, NOTE_LINE, width - (value and value.widest + em or 0),
            { max = 3, how = "avoid_orphan" })
        local height = max(label.height, value and value.height or 0) + CARD_ROW * em
        plan.items[#plan.items + 1] = { x = round(x), y = round(y), w = round(width), h = max(1, plan:px(.05)) }
        plan:put(label, x, y + (height - label.height) / 2)
        if value then plan:put(value, 0, y + (height - value.height) / 2, x + width) end
        -- What is chosen now has a bar beside it.
        if row.is_on then
            plan.items[#plan.items + 1] = { x = round(x - .8 * em), y = round(y + .5 * em), w = plan:px(.3), h = round(height - em) }
        end
        rows[i] = { dimen = plan:area(left, y, outer, height), row = row, index = i }
        y = y + height
    end
    plan.areas.rows = rows
    local height = round(y + (#rows > 0 and .5 or 1.3) * em)
    local top = max(0, plan.h - (spec.bottom or 0) - height - plan:px(.3))
    for _i, item in ipairs(plan.items) do
        item.y = item.y + top
        item.glyph_y = item.glyph_y and item.glyph_y + top
    end
    for _i, row in ipairs(rows) do row.dimen.y = row.dimen.y + top end
    table.insert(plan.items, 1, { frame = max(1, plan:px(.08)), radius = plan:px(.8), x = left, y = top, w = outer, h = height })
    return plan:finish(Geom:new{ x = left, y = top, w = outer, h = height })
end

-- Another name for the same, see docs/contracts-profile.md.
screen.box = screen.band

return screen
