-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Modules for the home screen of the plugin SimpleUI: the book to go on with, the last
seven days as bars and as books on a shelf, and one question a day about the own reading. A tap
opens the book, or the page behind it; on an answer it shows the right one.

    simpleui.register(plugin)    plugin: ours. Call it whenever KOReader makes it
    simpleui.refresh()           draws the home screen again if it would say something else now

The contract is SimpleUI's, "ADDING AN EXTERNAL MODULE" in its
modules/sui_moduleregistry.lua. The reader adds a module in SimpleUI's own menu;
until then it is off. Without SimpleUI, or if its contract has changed, nothing
happens. Fonts, sizes and colours are SimpleUI's, so that it looks like its neighbours.
]]

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local GestureRange = require("ui/gesturerange")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local logger = require("logger")
local _ = require("readingprofile_l10n")
local api = require("readingprofile_api")
local phrases = require("readingprofile_phrases")
local quiz = require("readingprofile_quiz")
local recorder = require("readingprofile_recorder")
local shelf = require("readingprofile_shelf")

local ID = "readingprofile"
local HEADLINE_LINES, SENTENCE_LINES = 2, 3
local ELEMENTS = { "headline", "sentence" }
-- A full bar of the week is the longest day, but never less than this.
local FULL_S = 1800
-- The parts of the day, from light to dark. On a dark tile the other way round.
local BAND_GREYS = { m = 0xCC, d = 0x99, e = 0x55, n = 0x00 }
-- The shelf: how tall the highest book is, in lines of text.
local BOOK_LINES = 4
-- An answer to choose, in lines of text; its bar, and the grey of those that are wrong.
local ANSWER_LINES, WRONG_GREY = 1.7, 0xBB

local simpleui = {}

-- SimpleUI's registry that has our module. After an update of SimpleUI it is another.
local registry
-- Our plugin, if neither the book nor the file browser has it.
local plugin
-- By module id, what it says: { day, top, big, say, days, answers }, or { day, is_empty }: it takes no
-- place. It stays while something new is worked out, but only on its day.
local shown = {}
-- By module id, what was drawn last: { words, now() }. now() gives the words it would get now.
local drawn = {}

local function report(err)
    logger.warn("ReadingProfile: problem in", "SimpleUI", tostring(err):match("[%w_]+%.lua:%d+") or "")
end

local function say(key, values)
    return phrases.text(key, values, _.env()) or key
end

-- What it says ---------------------------------------------------------------------------

-- What can be seen of it, as one text.
local function look(words)
    if words.is_empty then return "" end
    local parts = { words.top or "", words.big, words.say or "" }
    for _i, day in ipairs(words.days or {}) do
        parts[#parts + 1] = day.day
        parts[#parts + 1] = math.floor(day.read_s / 60)
        for _j, band in ipairs(shelf.BANDS) do parts[#parts + 1] = math.floor(day.band_s[band] / 60) end
        for _j, book in ipairs(day.books) do
            parts[#parts + 1] = ("%d %d %d"):format(book.id, book.read_s / 60, (book.is_finished and 1 or book.place or 0) * 100)
        end
    end
    for _i, one in ipairs(words.answers or {}) do
        parts[#parts + 1] = one.text
        parts[#parts + 1] = one.note or ""
    end
    parts[#parts + 1] = tostring(words.guess)
    return table.concat(parts, "\n")
end

local function is_same(a, b) return look(a) == look(b) end

-- The home screen again. If it isn't in front, it asks us when it comes back.
local function refresh_home()
    local home = package.loaded["screens/sui_homescreen"]
    if type(home) ~= "table" or type(home.refreshNow) ~= "function" then return end
    local ok, err = pcall(home.refreshNow)
    if not ok then report(err) end
end

-- Only for other words: on e-ink every redraw is seen.
local function refresh_if_new()
    for _id, last in pairs(drawn) do
        if not is_same(last.words, last.now()) then
            -- What is still there comes back in when it is drawn; a module that was taken out doesn't.
            drawn = {}
            return refresh_home()
        end
    end
end

simpleui.refresh = refresh_if_new

local function sentences(...)
    local list = {}
    for i = 1, select("#", ...) do list[#list + 1] = (select(i, ...)) end
    return #list > 0 and table.concat(list, " ") or nil
end

local function continue_words(facts)
    local chapter, book = facts.last_chapter, facts.last_book
    if not chapter and not book then return nil end
    local values = book and { left_s = book.left_s, day = book.around_day, weekend = book.weekend,
        soon = book.around_day and book.around_day <= facts.days[#facts.days].day + 1 } or {}
    local guess = book and book.is_guess and say("home.guess") or nil
    if not chapter then
        return { top = book.title, big = say("open.left", values),
            say = sentences(book.around_day and say("home.finish", values) or guess, book.around_day and guess or nil) }
    end
    local fits = chapter.fits_before
        and say("home.fits", { at = math.floor(chapter.fits_before / 5 + .5) * 5 % 1440 }) or nil
    local whole = book and sentences(say("home.whole", values), book.around_day and say("home.finish", values) or nil) or nil
    return { top = chapter.title, big = say("home.chapter", { left_s = chapter.left_s }),
        say = fits and whole and fits .. "\n" .. whole or fits or whole }
end

local function week_words(facts)
    if not facts.shelf then return nil end
    local days, sum = facts.shelf.days, 0
    for _i, day in ipairs(days) do sum = sum + day.read_s end
    if sum < 60 then return { big = say("home.week_none"), days = days } end
    local values = { read_s = sum, today_s = days[#days].read_s }
    return { big = say("sofar.big", values), say = say("home.seven", values), days = days }
end

local function shelf_words(facts)
    if not facts.shelf then return nil end
    local days, line = facts.shelf.days, facts.shelf.line
    if not line then return { big = say("home.week_none"), days = days, is_shelf = true } end
    return { top = line.title, big = say(line.key, line.values), say = say("home.shelf_say"), days = days, is_shelf = true }
end

local function kept_quiz()
    local settings = G_reader_settings:readSetting("readingprofile")
    return type(settings) == "table" and settings.quiz or nil
end

local function keep_quiz(kept)
    local settings = G_reader_settings:readSetting("readingprofile")
    settings = type(settings) == "table" and settings or {}
    settings.quiz = kept
    G_reader_settings:saveSetting("readingprofile", settings)
end

-- One answer in words.
local function answer_text(id, value, title, is_exact)
    local kind, env = quiz.KINDS[id], _.env()
    if kind == "title" then return phrases.as("label", title, env) end
    if kind == "band" then return say("band." .. value) end
    if kind == "weekday" then return phrases.as("weekday_start", value, env) end
    if kind == "time" then return phrases.as(is_exact and "length" or "short", value, env) end
    return phrases.as(kind, value, env)
end

local function quiz_words(facts)
    if not facts.questions then return nil end
    if not facts.days then return false end
    local kept = kept_quiz()
    local question, now = quiz.pick(facts.questions, kept, facts.days[#facts.days].day)
    if not question then return false end
    if now ~= kept then keep_quiz(now) end
    local id, answers, guess = question.id, {}, nil
    for i, option in ipairs(question.options) do
        local note = option.note and (quiz.NOTES[id] == "time" and phrases.short(option.note, _.env())
            or phrases.number(option.note, _.env())) or nil
        answers[i] = { text = answer_text(id, option.value, option.title), value = option.value, amount = option.amount,
            note = note, is_right = i == question.answer }
        if option.value == now.guess then guess = i end
    end
    local asked = say("quiz." .. id)
    if now.guess == nil then
        return { big = asked, answers = answers,
            say = question.title or say(question.period and "home.quiz_" .. question.period or "home.quiz_tap") }
    end
    local right = question.options[question.answer]
    return { big = answer_text(id, question.exact, right.title, true), say = question.title or asked, answers = answers,
        guess = guess or 0 }
end

-- What each module says of the facts: { top, big, say, days }, false for no place at all, or nil if
-- there is nothing yet. learning: what stands there until then.
local MODULES = {
    { id = ID .. "_book", name = "home.continue", label = "home.continue_label", learning = { "home.no_book", "home.no_book_s" },
        before = { "home.open_book" }, opens_book = true, event = "onShowReadingBook", words = continue_words },
    { id = ID .. "_week", name = "home.your_week", label = "label.week", learning = { "home.learning", "home.learning_s" },
        event = "onShowReadingProfile", rows = 7, words = week_words },
    { id = ID .. "_shelf", name = "home.your_shelf", label = "label.shelf", learning = { "home.learning", "home.learning_s" },
        event = "onShowReadingProfile", rows = 7, words = shelf_words },
    { id = ID, name = "home.quiz", label = "home.quiz_label", learning = { "home.learning", "home.learning_s" },
        event = "onShowReadingProfile", rows = 6, has_answers = true, words = quiz_words },
}
-- Until 0.8.1 there was a module for today. Today is part of the week now: where that isn't shown,
-- the week takes its place.
local OLD = { id = ID .. "_today", replaced_by = ID .. "_week", name = "home.your_week", label = "label.week",
    learning = MODULES[2].learning, event = "onShowReadingProfile", rows = 7, words = week_words }

local function current(kind)
    local day, last = os.date("%Y-%m-%d"), shown[kind.id]
    local facts = api.facts(refresh_if_new)
    if facts and facts.is_recording then
        local words = kind.words(facts)
        if words == nil then words = { big = say(kind.learning[1]), say = say(kind.learning[2]) } end
        words = words or { is_empty = true }
        words.day = day
        shown[kind.id] = words
    elseif facts or not last or last.day ~= day then
        local before = kind.before or { "home.open", "home.open_s" }
        shown[kind.id] = { day = day, big = say(before[1]), say = before[2] and say(before[2]) or nil, is_invitation = true }
    end
    return shown[kind.id]
end

-- Something was deleted: what is shown may name it. It goes at once, the new words follow.
api.on_clear = function()
    shown = {}
    if kept_quiz() then keep_quiz(nil) end
    refresh_if_new()
end

local function open_page(event)
    for _i, name in ipairs({ "apps/reader/readerui", "apps/filemanager/filemanager" }) do
        local class = package.loaded[name]
        local ours = class and class.instance and class.instance.readingprofile
        if ours then
            ours[event](ours)
            return true
        end
    end
    if plugin then plugin[event](plugin) end
    return true
end

-- The shelf -----------------------------------------------------------------------------

-- Black, or white on a dark tile, and what goes with it.
local function shades(ink)
    local is_dark = ink:getColor8().a < 0x80
    return { read = is_dark and Blitbuffer.COLOR_GRAY_2 or Blitbuffer.COLOR_WHITE,
        left = is_dark and Blitbuffer.COLOR_GRAY_D or Blitbuffer.COLOR_GRAY_5,
        band = is_dark and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK }
end

local Bookshelf = Widget:extend{}

function Bookshelf:getSize()
    local line = self.line_h
    -- Above the books there is room for the mark of a finished one.
    self.book_h, self.board_h = math.floor(line * BOOK_LINES), math.max(2, math.floor(line * 0.16))
    return Geom:new{ w = self.width, h = line + self.book_h + self.board_h }
end

function Bookshelf:paint_text(bb, words, middle, bottom)
    local widget = TextWidget:new{ text = words, face = self.face, bold = true, fgcolor = self.ink }
    local size = widget:getSize()
    widget:paintTo(bb, math.floor(middle - size.w / 2), math.floor(bottom - size.h))
    widget:free()
end

-- One book: dark up to where the reader is in it, with the bands of a spine.
function Bookshelf:paint_book(bb, x, bottom, w, h, place, color)
    local round, thin = math.min(4, math.floor(w / 4)), math.max(1, math.floor(self.line_h / 14))
    local read_h = math.floor(h * place + 0.5)
    bb:paintRoundedRect(x, bottom - h, w, h, read_h >= h and color.read or color.left, round)
    if read_h > 0 and read_h < h then
        bb:paintRect(x, bottom - read_h, w, math.max(0, read_h - round), color.read)
        bb:paintRoundedRect(x, bottom - math.min(read_h, 2 * round + 1), w, math.min(read_h, 2 * round + 1), color.read, round)
    end
    for _i, part in ipairs({ 0.1, 0.15, 0.85, 0.9 }) do
        bb:paintRect(x, bottom - h + math.floor(h * part), w, thin, color.band)
    end
    bb:paintBorder(x, bottom - h, w, h, thin, color.read, round)
end

function Bookshelf:paintTo(bb, x, y)
    local size, color = self:getSize(), shades(self.ink)
    self.dimen = Geom:new{ x = x, y = y, w = size.w, h = size.h }
    local bottom, gap = y + size.h - self.board_h, math.max(1, math.floor(self.column * 0.02))
    local least, pile_w = math.max(6, math.floor(self.room * 0.07)), math.floor(self.room * 0.25)
    for i, day in ipairs(self.days) do
        local widths, in_pile = shelf.widths(day.books, self.room, least, gap, pile_w)
        local sum = gap * math.max(0, #widths - 1) + (in_pile > 0 and pile_w + gap or 0)
        for _j, width in ipairs(widths) do sum = sum + width end
        local at = x + math.floor(self.column * (i - 0.5) - sum / 2)
        for j, width in ipairs(widths) do
            local book = day.books[j]
            local h = math.floor(self.book_h * shelf.height(book.id))
            self:paint_book(bb, at, bottom, width, h, book.is_finished and 1 or book.place or 0, color)
            if book.is_finished then self:paint_text(bb, "✓", at + width / 2, bottom - h) end
            at = at + width + gap
        end
        if in_pile > 0 then
            local h = math.max(4, math.floor(self.line_h * 0.3))
            local count = math.min(in_pile, 4)
            for j = 1, count do
                local inset = j % 2 * math.floor(pile_w * 0.1)
                bb:paintRect(at + inset, bottom - j * h, pile_w - 2 * inset, h - 1, color.left)
                bb:paintBorder(at + inset, bottom - j * h, pile_w - 2 * inset, h - 1, 1, color.read)
            end
            self:paint_text(bb, "+" .. in_pile, at + pile_w / 2, bottom - count * h)
        end
    end
    bb:paintRect(x, bottom, size.w, self.board_h, color.read)
end

-- The module ----------------------------------------------------------------------------

local function make_module(kind)
    local ID = kind.id
    local Config = require("infra/sui_config")
    local UI = require("infra/sui_core")
    local Settings = require("infra/sui_store")
    local Style = require("features/sui_style")
    local Chrome = require("features/sui_module_chrome")

    local M = { id = ID, name = say(kind.name), label = say(kind.label or kind.name), category = "stats",
        enabled_key = ID .. "_enabled", default_on = false, text_elems = ELEMENTS }

    if Config.declareTextVariants then Config.declareTextVariants(ID, { headline = "bold" }) end
    if Config.declareTextColors then Config.declareTextColors(ID, ELEMENTS, {}) end

    local function align_key(pfx) return (pfx or "") .. ID .. "_align" end

    local function open(ctx)
        local item = kind.opens_book and require("readhistory").hist[1]
        if item and item.file and not item.dim and type(ctx.open_fn) == "function" then
            ctx.open_fn(item.file)
            return true
        end
        local last = shown[ID]
        return open_page(last and last.is_invitation and "onShowReadingProfile" or kind.event)
    end

    local function words_of(ctx)
        if recorder.is_switched_off() then return { is_empty = true } end
        if kind.replaced_by and Settings:readSetting((ctx.pfx or "") .. kind.replaced_by .. "_enabled") == true then
            return { is_empty = true }
        end
        return current(kind)
    end

    local function has_drawn(words, pfx)
        drawn[ID] = { words = words, now = function() return words_of({ pfx = pfx }) end }
    end

    local function body(words, w, ctx)
        local scale = Config.getModuleScale(ID, ctx.pfx) * (ctx.landscape_factor or 1)
        local styles = Config.resolveTextStyles(ctx, ID, ELEMENTS)
        local ink = ctx.ink or Chrome.PLAIN_INK
        local align = Config.getAlignment(align_key(ctx.pfx))
        local function face_of(element, size)
            return Style.getTextFace(styles[element], math.max(7, math.floor(size * scale * styles[element].scale)))
        end
        local function text(string_, element, size, color, lines, width, alignment, is_bold)
            local face, bold = face_of(element, size)
            bold = is_bold or bold
            local options = { text = string_, face = face, bold = bold, width = width or w, alignment = alignment or align,
                fgcolor = Style.textColor(styles[element], ctx.palette, color) }
            local box = UI.makeTextBox(options, ctx.text_alpha)
            local inner = box._inner or box
            local most = inner.line_height_px and inner.line_height_px * lines
            if most and inner:getSize().h > most then
                box:free()
                options.height, options.height_adjust, options.height_overflow_show_ellipsis = most, true, true
                box = UI.makeTextBox(options, ctx.text_alpha)
            end
            return box
        end
        local gap = math.max(1, math.floor(UI.PAD2 / 2 * scale))

        -- The largest size up to that of the sentence at which each of them fits into `room`.
        local function size_for(list, room)
            local face, bold = face_of("sentence", Style.FS_DETAIL)
            local widest = 1
            for _i, one in ipairs(list) do
                local widget = TextWidget:new{ text = one, face = face, bold = bold or true }
                widest = math.max(widest, widget:getSize().w)
                widget:free()
            end
            return Style.FS_DETAIL * math.min(1, room / widest)
        end

        local function short_time(read_s)
            local minutes = math.floor(read_s / 60 + 0.5)
            return minutes < 1 and "–" or phrases.short(minutes * 60, _.env()), minutes
        end

        -- A bar for each day: its times of the day from light to dark, and what they add up to.
        local function rows_of(days)
            local names, times, full, seen = {}, {}, FULL_S, {}
            for i, day in ipairs(days) do
                names[i] = i == #days and say("label.today") or phrases.weekday_short(day.day, _.env())
                times[i] = short_time(day.read_s)
                full = math.max(full, day.read_s)
                for _j, band in ipairs(shelf.BANDS) do seen[band] = seen[band] or day.band_s[band] >= 60 end
            end
            local function column(list)
                local widest = 0
                for i, one in ipairs(list) do
                    local face, bold = face_of("sentence", Style.FS_DETAIL)
                    local widget = TextWidget:new{ text = one, face = face, bold = i == #list or bold }
                    widest = math.max(widest, widget:getSize().w)
                    widget:free()
                end
                return math.ceil(widest) + 2
            end
            local names_w, times_w = column(names), column(times)
            local room = w - names_w - times_w - 2 * UI.PAD2
            local on_dark = ink.blk:getColor8().a >= 0x80
            local function grey(band) return Blitbuffer.Color8(on_dark and 0xFF - BAND_GREYS[band] or BAND_GREYS[band]) end
            local list, bar_h = VerticalGroup:new{ align = "left" }, nil
            for i, day in ipairs(days) do
                local is_today = i == #days
                local color = is_today and ink.blk or ink.sub
                local name = text(names[i], "sentence", Style.FS_DETAIL, color, 1, names_w, "left", is_today)
                bar_h = bar_h or math.max(2, math.floor(name:getSize().h * 0.5))
                local row, used = HorizontalGroup:new{ align = "center", name, HorizontalSpan:new{ width = UI.PAD2 } }, 0
                for _j, band in ipairs(shelf.BANDS) do
                    local bar_w = math.floor(room * day.band_s[band] / full)
                    if day.band_s[band] >= 60 then
                        bar_w = math.min(math.max(2, bar_w), room - used)
                        row[#row + 1] = LineWidget:new{ background = grey(band), dimen = Geom:new{ w = bar_w, h = bar_h } }
                        used = used + bar_w
                    end
                end
                row[#row + 1] = HorizontalSpan:new{ width = room - used + UI.PAD2 }
                row[#row + 1] = text(times[i], "sentence", Style.FS_DETAIL, color, 1, times_w, "right", is_today)
                list[i] = row
            end
            -- What the greys mean, for those that are there.
            local legend = HorizontalGroup:new{ align = "center" }
            for _i, band in ipairs(shelf.BANDS) do
                if seen[band] then
                    local face, bold = face_of("sentence", Style.FS_DETAIL * 0.85)
                    legend[#legend + 1] = HorizontalSpan:new{ width = #legend > 0 and 2 * UI.PAD2 or 0 }
                    legend[#legend + 1] = LineWidget:new{ background = grey(band), dimen = Geom:new{ w = bar_h, h = bar_h } }
                    legend[#legend + 1] = HorizontalSpan:new{ width = math.floor(UI.PAD2 / 2) }
                    legend[#legend + 1] = TextWidget:new{ text = say("band." .. band), face = face, bold = bold, fgcolor = ink.sub }
                end
            end
            if #legend > 0 then
                list[#list + 1] = VerticalSpan:new{ width = gap }
                list[#list + 1] = HorizontalGroup:new{ HorizontalSpan:new{ width = names_w + UI.PAD2 }, legend }
            end
            return list
        end

        -- A shelf with the books of each day, and the time under it.
        local function shelf_of(days)
            local column = math.floor(w / #days)
            local names, times, clocks = {}, {}, {}
            for i, day in ipairs(days) do
                names[i] = i == #days and say("label.today") or phrases.weekday_short(day.day, _.env())
                local minutes
                times[i], minutes = short_time(day.read_s)
                -- Hours and minutes in words are long in some languages.
                clocks[i] = minutes < 60 and times[i] or ("%d:%02d"):format(minutes / 60, minutes % 60)
            end
            local room = column - 2 * math.max(1, math.floor(column * 0.03))
            if size_for(times, room) < Style.FS_DETAIL then times = clocks end
            local function row(list, size)
                local group = HorizontalGroup:new{ align = "top" }
                for i, one in ipairs(list) do
                    group[i] = text(one, "sentence", size, i == #list and ink.blk or ink.sub, 1, column, "center", i == #list)
                end
                return group
            end
            local row1, row2 = row(names, size_for(names, room)), row(times, size_for(times, room))
            local face = face_of("sentence", Style.FS_DETAIL * 0.8)
            local books = Bookshelf:new{ width = w, column = column, room = room, line_h = row1:getSize().h, days = days,
                face = face, ink = ink.blk }
            return VerticalGroup:new{ align = "left", books, VerticalSpan:new{ width = gap }, row1, row2 }
        end

        -- The answers: to choose from, and then in the same places how they compare. The one that
        -- was chosen keeps its frame.
        local function answers_of(answers, guess)
            local list, buttons = VerticalGroup:new{ align = "left" }, {}
            local line, pad = math.max(1, math.floor(UI.PAD2 / 8)), UI.PAD2
            local room = w - 2 * (pad + line)
            local on_dark = ink.blk:getColor8().a >= 0x80
            local wrong = Blitbuffer.Color8(on_dark and 0xFF - WRONG_GREY or WRONG_GREY)
            local most, notes_w, names_w, row_h = 0, 0, 0, nil
            local function width_of(string_, is_bold)
                local face, bold = face_of("sentence", Style.FS_DETAIL)
                local widget = TextWidget:new{ text = string_, face = face, bold = is_bold or bold }
                local width = widget:getSize().w
                widget:free()
                return math.ceil(width) + 2
            end
            for _i, one in ipairs(answers) do
                most = math.max(most, one.amount)
                names_w = math.max(names_w, width_of(one.text, true))
                notes_w = math.max(notes_w, one.note and width_of(one.note, true) or 0)
            end
            names_w = math.min(names_w, math.floor(room * 0.5))
            for i, one in ipairs(answers) do
                local content
                if guess then
                    local bold, color = one.is_right, one.is_right and ink.blk or ink.sub
                    local name = text(one.text, "sentence", Style.FS_DETAIL, color, 1, names_w, "left", bold)
                    local line_h = name:getSize().h
                    row_h = row_h or math.floor(line_h * ANSWER_LINES)
                    local bar_room = room - names_w - pad - (notes_w > 0 and notes_w + pad or 0)
                    local bar_w = math.max(2, math.floor(bar_room * one.amount / most))
                    content = HorizontalGroup:new{ align = "center", name, HorizontalSpan:new{ width = pad },
                        LineWidget:new{ background = one.is_right and ink.blk or wrong,
                            dimen = Geom:new{ w = bar_w, h = math.max(2, math.floor(line_h * 0.6)) } },
                        HorizontalSpan:new{ width = bar_room - bar_w } }
                    if notes_w > 0 then
                        content[#content + 1] = HorizontalSpan:new{ width = pad }
                        content[#content + 1] = text(one.note or "", "sentence", Style.FS_DETAIL, color, 1, notes_w, "right", bold)
                    end
                else
                    content = text(one.text, "sentence", Style.FS_DETAIL, ink.blk, 1, room, "center")
                    row_h = row_h or math.floor(content:getSize().h * ANSWER_LINES)
                end
                local has_frame = not guess or guess == i
                local frame = FrameContainer:new{ bordersize = has_frame and line or 0, color = ink.blk, margin = has_frame and 0 or line,
                    padding = 0, radius = math.floor(row_h / 5),
                    CenterContainer:new{ dimen = Geom:new{ w = w - 2 * line, h = row_h }, content } }
                local row = frame
                if not guess then
                    row = InputContainer:new{ frame }
                    local size = frame:getSize()
                    row.dimen = Geom:new{ x = 0, y = 0, w = size.w, h = size.h }
                    row.ges_events = { TapAnswer = { GestureRange:new{ ges = "tap", range = function() return row.dimen end } } }
                    row.onTapAnswer = function()
                        local kept = kept_quiz()
                        if not kept then return true end
                        kept.guess = one.value
                        keep_quiz(kept)
                        refresh_home()
                        return true
                    end
                    if ctx.kbStops then UI.makeFocusable(row, row.onTapAnswer) end
                    buttons[i] = row
                end
                if i > 1 then list[#list + 1] = VerticalSpan:new{ width = gap } end
                list[#list + 1] = row
            end
            return list, buttons
        end

        local group = VerticalGroup:new{ align = "center", VerticalSpan:new{ width = UI.PAD2 } }
        local function add(widget)
            if #group > 1 then group[#group + 1] = VerticalSpan:new{ width = gap } end
            group[#group + 1] = widget
        end
        if words.top then add(text(words.top, "sentence", Style.FS_DETAIL, ink.sub, 1)) end
        add(text(words.big, "headline", Style.FS_TITLE, ink.blk, HEADLINE_LINES))
        if words.say then add(text(words.say, "sentence", Style.FS_DETAIL, ink.sub, SENTENCE_LINES)) end
        if words.days then
            add(VerticalSpan:new{ width = gap })
            add(words.is_shelf and shelf_of(words.days) or rows_of(words.days))
        end
        if words.answers then
            local list
            list, group.rp_buttons = answers_of(words.answers, words.guess)
            add(VerticalSpan:new{ width = gap })
            add(list)
        end
        group[#group + 1] = VerticalSpan:new{ width = UI.PAD2 }
        return group
    end

    local function put_stop(content, ctx)
        if not ctx.kbStops then return end
        ctx.kbStops(ID, { { id = ID, widget = content } })
        if not kind.has_answers then return end
        for i = 1, 3 do
            local button = content[1].rp_buttons and content[1].rp_buttons[i]
            ctx.kbStops(ID .. ":" .. i, button and { { id = ID .. ":" .. i, widget = button } } or {})
        end
    end

    function M.build(w, ctx)
        local words = words_of(ctx)
        has_drawn(words, ctx.pfx)
        if words.is_empty then return nil end
        local function open_it() return open(ctx) end
        local content = InputContainer:new{ rp_w = w, rp_words = words, body(words, w, ctx) }
        local size = content[1]:getSize()
        content.dimen = Geom:new{ x = 0, y = 0, w = size.w, h = size.h }
        content.ges_events = { TapProfile = { GestureRange:new{ ges = "tap",
            range = function() return content.dimen end } } }
        content.onTapProfile = open_it
        if ctx.kbStops then UI.makeFocusable(content, open_it) end
        put_stop(content, ctx)
        return content
    end

    -- True if it says something else now, "rebuild" if that needs another height.
    local function update(content, ctx)
        local words, old = words_of(ctx), content.rp_words
        if is_same(words, old) then return false end
        if words.is_empty then return "rebuild" end
        local new = body(words, content.rp_w, ctx)
        if new:getSize().h ~= content[1]:getSize().h then
            new:free()
            return "rebuild"
        end
        content[1]:free()
        content[1], content.rp_words = new, words
        has_drawn(words, ctx.pfx)
        put_stop(content, ctx)
        return true
    end

    M.onResume = update

    -- After a wake: it may be another day.
    function M.updateStats(content, ctx)
        local result = update(content, ctx)
        if result ~= "rebuild" then return result end
        UIManager:nextTick(refresh_home)
        return false
    end

    -- An estimate, as in SimpleUI's own modules: one line, two under it and the days.
    function M.getHeight(ctx)
        local scale = Config.getModuleScale(ID, ctx and ctx.pfx) * (ctx and ctx.landscape_factor or 1)
        local styles = Config.resolveTextStyles(ctx, ID, ELEMENTS)
        local function line_h(element, size)
            return Style.faceHeight((Style.getTextFace(styles[element],
                math.max(7, math.floor(size * scale * styles[element].scale)))))
        end
        return 2 * UI.PAD2 + math.floor(UI.PAD2 / 2 * scale) + line_h("headline", Style.FS_TITLE)
            + (2 + (kind.rows or 0)) * line_h("sentence", Style.FS_DETAIL)
    end

    function M.getMenuItems(menu)
        local pfx, refresh, translate = menu.pfx, menu.refresh, menu._ or _
        return Config.buildModuleMenu({
            appearance = {
                size = { Config.makeScaleItem({
                    text_func = function() return translate("Scale") end,
                    enabled_func = function() return not Config.isScaleLinked() end,
                    title = translate("Scale"),
                    info = translate("Scale for this module.\n100% is the default size."),
                    get = function() return Config.getModuleScalePct(ID, pfx) end,
                    set = function(value) Config.setModuleScale(value, ID, pfx) end,
                    refresh = refresh,
                }) },
                text = { mod_id = ID, elems = ELEMENTS,
                    labels = { headline = say("home.headline"), sentence = say("home.sentence") },
                    info = translate("Size of this text.\n100% is the default size."),
                    pfx = pfx, refresh = refresh, _lc = translate },
                extra = { Config.makeAlignmentItem{ key = align_key(pfx), refresh = refresh, _lc = translate } },
            },
        }, menu)
    end

    -- Drawing the home screen must never fail because of us.
    for name, on_error in pairs({ build = false, onResume = false, updateStats = false, getHeight = 0,
        getMenuItems = false }) do
        local fn = M[name]
        M[name] = function(...)
            local ok, result = pcall(fn, ...)
            if ok then return result end
            report(result)
            return on_error or nil
        end
    end
    return M
end

-- Whether the reader has the module for today on one of the home screens.
local function has_old()
    local settings = require("infra/sui_store")
    if type(settings.iterateKeys) ~= "function" then return false end
    for key, value in settings:iterateKeys() do
        if value == true and type(key) == "string" and key:sub(-#OLD.id - 8) == OLD.id .. "_enabled" then return true end
    end
    return false
end

function simpleui.register(ours)
    plugin = ours or plugin
    -- All plugins are loaded before the first one is made, so SimpleUI is there by
    -- now, whichever of us comes first.
    local ok, theirs = pcall(require, "modules/moduleregistry")
    if not ok or type(theirs) ~= "table" or type(theirs.register) ~= "function" or theirs == registry then return end
    local err
    ok, err = pcall(function()
        -- All of them, or none if SimpleUI has changed.
        local made = {}
        for i, kind in ipairs(MODULES) do made[i] = make_module(kind) end
        if has_old() then made[#made + 1] = make_module(OLD) end
        for _i, module in ipairs(made) do theirs.register(module) end
    end)
    if ok then registry = theirs else report(err) end
end

return simpleui
