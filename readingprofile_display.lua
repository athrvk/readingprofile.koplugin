-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The time left in the chapter: what the line says, where it stands, and the log of
what it said.

    d = display.new(ui, recorder)        one per open document
    display.place()                      "page", "bar", "header" (KOReader's top bar) or "off"
    display.align()                      "left", "center" or "right", on the page
    display.wants_stops()                whether it also names the next good place to stop
    d:set_place(place), d:set_align(align), d:set_stops(is_on)    from the menu
    d:no_room()                          why it can't stand on the page of this book
    d:give_back(is_closing)              leaves KOReader's bar as it was

On the page it is readingprofile_line.lua that draws it, and KOReader's status bar has
nothing to do with it. In the bar it is one of KOReader's items, in KOReader's font.

The recorder calls the methods named after what happened: turned, scrolled, painted, woke,
asleep, stopped. They run in its protect(); after an error it calls failed().

- The text is made when a page is turned, before it is drawn, so it appears
  with the page and costs no extra refresh. On a wake it is made again.
- Only the page a book opens on is there before we know anything. There the line is
  drawn once more, by itself, as soon as there is something to say. The line that the
  last book was closed with is kept: opened again on that page, in the same letters, it
  has it from the start, and is drawn again only if it says something else by now.
- There is no timer for the text. The only ones are for counting the pages ahead,
  shortly after a page turn, and they end by themselves.
- KOReader saves the settings of its bar. Ours are only in there while a book is
  open and being recorded; what was there before comes back.
]]

local BD = require("ui/bidi")
local ConfirmBox = require("ui/widget/confirmbox")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local _ = require("readingprofile_l10n")
local T = require("ffi/util").template
local backmatter = require("readingprofile_backmatter")
local constants = require("readingprofile_constants")
local eta = require("readingprofile_eta")
local goal = require("readingprofile_goal")
local page_line = require("readingprofile_line")
local predictor = require("readingprofile_predictor")
local scroll = require("readingprofile_scroll")

local SETTINGS_KEY = "readingprofile"
-- How often the page a book opens on looks whether the old pages were read again.
local MODEL_TRIES = 15
-- Seconds of rest before counting begins, and between two slices. Someone who is
-- flipping pages never gets as far as the first.
local REST_S, BREAK_S = 0.3, 0.1
-- How far the average page may be off for the rest of a chapter.
local ROUGH_SHARE = 0.2
-- Bytes of a line that is taken from the settings.
local LONGEST_KEPT = 300

local display = {}

local function settings()
    local saved = G_reader_settings:readSetting(SETTINGS_KEY)
    return type(saved) == "table" and saved or {}
end

local function save(name, value)
    local saved = settings()
    saved[name] = value
    G_reader_settings:saveSetting(SETTINGS_KEY, saved)
end

-- Before there was a line on the page "bottom" and "top" were KOReader's two bars.
local function known(place)
    return (place == "bar" or place == "header" or place == "off") and place or "page"
end

function display.place()
    return known(settings().line)
end

function display.save_place(place)
    -- Where it comes back when it is switched on again without the menu.
    if place == "off" and display.place() ~= "off" then save("line_on", display.place()) end
    save("line", place)
end

function display.toggled_place()
    if display.place() ~= "off" then return "off" end
    local before = known(settings().line_on)
    return before == "off" and "page" or before
end

local ALIGNS = { left = true, center = true, right = true }

-- Where the lines of a text begin, for who hasn't chosen.
function display.align()
    local align = settings().line_align
    return ALIGNS[align] and align or BD.mirroredUILayout() and "right" or "left"
end

function display.save_align(align)
    save("line_align", align)
end

function display.wants_stops()
    return settings().stops ~= false
end

-- Words -------------------------------------------------------------------------

-- With a file of translations that isn't finished: all of the line or nothing.
local PARTS = { "%1 min", "%1 h", "%1 h %2 min", "%1 left in chapter", "%1 left in book", "About %1 left in chapter",
    "About %1 left in book", "%1 left in this part", "About %1 left in this part", "%1 to your stop", "About %1 to your stop" }

local function duration(minutes)
    local _ = _.whole(PARTS)
    local hours, rest = math.floor(minutes / 60), minutes % 60
    if hours == 0 then return T(_("%1 min"), rest) end
    if rest == 0 then return T(_("%1 h"), hours) end
    return T(_("%1 h %2 min"), hours, rest)
end

-- Whole sentences, because other languages put the parts in another order.
local function words_for(line, is_book, is_part)
    if line.key == "learning" then return _("Learning your reading speed") end
    if line.key == "front" then
        -- @translators On the title page, the list of contents and the like: so many pages until the preface or first chapter.
        return T(_.ngettext("The book begins in %1 page", "The book begins in %1 pages", line.pages), line.pages)
    end
    -- @translators A part of the book that is no chapter: a preface, a foreword, the acknowledgements, the notes.
    if line.key == "last_page" and is_part then return _("Last page of this part") end
    if line.key == "last_page" then return _("Last page of the chapter") end
    if line.key ~= "left" then return nil end
    local _ = _.whole(PARTS)
    if is_part and not is_book then
        -- @translators A part of the book that is no chapter, such as a preface. %1 is a time such as "13 min".
        return T(line.about and _("About %1 left in this part") or _("%1 left in this part"), duration(line.minutes))
    end
    if line.about then
        -- @translators A rough time. %1 is one such as "45 min" or "1 h 30 min".
        return T(is_book and _("About %1 left in book") or _("About %1 left in chapter"), duration(line.minutes))
    end
    -- @translators %1 is a time such as "13 min" or "1 h 25 min".
    return T(is_book and _("%1 left in book") or _("%1 left in chapter"), duration(line.minutes))
end

-- The chapter's time with the next good place to stop.
local function words_with_stop(text, stop)
    if stop.is_here then
        -- @translators %1 is the time left in the chapter, such as "32 min left in chapter".
        return T(_("%1, good place to stop on this page"), text)
    end
    -- @translators %1 is the time left in the chapter, such as "32 min left in chapter", %2 a time such as "6 min".
    return T(_("%1, good place to stop in %2"), text, duration(stop.minutes))
end

-- For who has chosen where to stop.
local function words_for_goal(line)
    if line.is_here then return _("Your stop is on this page") end
    local _ = _.whole(PARTS)
    if line.about then
        -- @translators A rough time to the place where the reader wants to stop. %1 is one such as "45 min".
        return T(_("About %1 to your stop"), duration(line.minutes))
    end
    -- @translators The time to the place where the reader wants to stop. %1 is one such as "13 min".
    return T(_("%1 to your stop"), duration(line.minutes))
end

-- KOReader's compact status bar makes every space as thin as a hair, which leaves no
-- gap between words. It doesn't know this one.
local function with_firm_spaces(text)
    return (text:gsub(" ", "\u{00A0}"))
end

-- The line -----------------------------------------------------------------------

--[[
    text      what the line says, nil for nothing
    line      what eta said: { key, minutes }
    is_book   it is about the end of the book: there are no chapters
    is_part   it is about something that is no chapter, such as a preface
    page_line the one on the page
    is_first  the page the book opened on is still there, and may have a line soon
    kept      what that page was drawn with, from when the book was closed on it
    has_told  counting for that page is over
    is_covered  it has to wait for that until a window goes away
    logged_stops  [id] = true: it has its row
    stop      the next good place to stop, if it is worth a word: { is_here, minutes, id }
    unlogged  the row for a new text, written once it can be seen
    awaits_paint  the page or bar with that text hasn't been drawn yet
    is_stale  it was drawn with an older text and has to be drawn again
]]
local Display = {}
Display.__index = Display

function display.new(ui, recorder)
    local self = setmetatable({ ui = ui, recorder = recorder, line = { key = "none" }, is_first = true, tries = 0 },
        Display)
    self.predictor = predictor.new(ui, recorder)
    -- Goes on without it.
    local ok, ahead = pcall(require, "readingprofile_ahead")
    self.ahead = ok and ahead.new(ui, self.predictor) or nil
    self.logged_stops = {}
    if ui.document and ui.registerTouchZones then
        local is_there, card = pcall(require, "readingprofile_card")
        if is_there then card.touch(self, ui) end
    end
    -- One function each, so that they can be found again to be removed.
    self.content = function() return self:current_text() end
    self.on_count = function() recorder:tell("count") end
    self.on_uncovered = function() recorder:tell("uncovered") end
    if settings().line_undo and (display.place() ~= "bar" or settings().recording == false) then self:restore_bar() end
    if settings().recording ~= false then self:attach() end
    return self
end

-- The line for the next time, if the book is closed on this page, and for the home screen what
-- is left of the chapter.
function Display:keep()
    local r, line = self.recorder, self.line
    local minutes = r.checksum and line and line.key == "left" and not self.is_book and not self.is_part and line.minutes or nil
    if minutes or settings().last_chapter then
        save("last_chapter", minutes and { book = r.checksum, left_s = 60 * minutes } or nil)
    end
    -- Not a countdown: the place may be over by then.
    local has_line = self.text and not self.is_unseen and display.place() == "page" and self.ui.rolling and r.checksum
    if not has_line and not settings().last_line then return end
    save("last_line", has_line and { book = r.checksum, layout = r.signature, page = r.place.page, text = self.text }
        or nil)
end

-- Before KOReader draws a page: the kept line belongs to the first one only. While the history
-- can't be opened nobody tells us that a page was turned.
function Display:before_paint()
    if not self.has_looked then
        self.has_looked = true
        self:take_kept()
    elseif self.kept and self.recorder:where().page ~= self.kept_page then
        self.kept = nil
        self:set_page_line()
    end
end

-- The history can't be opened: then there is no time at all.
function Display:unopened()
    if not self.kept then return end
    self.kept = nil
    self:set_page_line()
    self:draw()
end

function Display:take_kept()
    local kept, r = settings().last_line, self.recorder
    if type(kept) ~= "table" or type(kept.text) ~= "string" or #kept.text > LONGEST_KEPT or self.text or not self.is_first
            or not self.ui.rolling or display.place() ~= "page" then return end
    if kept.page ~= r:where().page or kept.layout ~= r:layout_signature() or kept.book ~= r:find_checksum() then
        return
    end
    self.kept, self.kept_page = kept.text, kept.page
    self:set_page_line()
end

-- Drawn with every page, also when a window goes away.
function Display:drawn()
    if self.is_covered and self.is_first then
        self.is_covered = false
        UIManager:tickAfterNext(self.on_uncovered)
    end
end

-- For KOReader, whenever it draws the bar.
function Display:current_text()
    return self.recorder.pv and self.text and with_firm_spaces(self.text) or nil
end

-- Sets text and line. True if the text is another one. to_goal: what is said instead of the
-- chapter's time, which goes into the log all the same, as one that nobody saw.
function Display:show(line, is_book, facts, to_goal)
    local chapter_text = words_for(line, is_book, self.is_part)
    local text = to_goal and words_for_goal(to_goal) or chapter_text
    self.line, self.is_book = line, is_book
    if text == self.text then return false end
    self.text = text
    self:set_page_line()
    facts = facts or {}
    facts.kind = "chapter_eta"
    facts.shown_key, facts.shown_text = line.key, chapter_text
    facts.shown_value = line.key == "left" and line.minutes or nil
    self.unlogged = self.recorder:stamp(facts)
    self.is_unseen = to_goal ~= nil
    self.awaits_paint = true
    return true
end

-- Why the line can't be on the page of any book like this one, and the setting that says
-- that the reader has been told: a PDF has no margin of ours, and in scroll mode none has.
local TOLD = { kind = "line_no_margin", scroll = "line_no_page", room = "line_no_room" }

function Display:has_no_margin()
    return not self.ui.rolling and "kind" or scroll.is_on(self.ui) and "scroll" or nil
end

-- Until the reader has been told, we work as ever, to know whether there would be a time at
-- all; after that nothing is counted for it.
function Display:is_off()
    local place = display.place()
    local why = place == "page" and self:has_no_margin()
    return place == "off" or why and settings()[TOLD[why]] == true or false
end

-- In scroll mode the recorder has to know what is on the screen.
local function is_lost(now) return now.is_scrolling and not now.new_from end

function Display:set_page_line()
    if not self.page_line then return end
    if display.place() == "page" and self.text and self.stop then
        return self.page_line:set_more(self.text, words_with_stop(self.text, self.stop), display.align())
    end
    self.page_line:set(display.place() == "page" and (self.text or self.kept) or nil, display.align())
end

-- What is known about the end of the chapter: columns of a prediction row, and
-- whether it is still learning. nil if nothing can be said.
function Display:estimate(now)
    local left = self.predictor:left(now.page, now.new_from, now.new_to)
    local answer = left and self.recorder:ask_model(left)
    if not answer then return nil end
    local all, rest = answer.all, answer.rest
    local floor_s = math.max(rest.mid_s, 1)
    -- Also refuses what isn't a number.
    if not (all.mid_s > 0 and all.mid_s < math.huge and rest.mid_s >= 0) then return nil end
    -- Part of this page has been read, but the pages after it are all still there.
    local mid_s = math.max(all.mid_s - now.page_elapsed_s, floor_s)
    local gone_s = all.mid_s - mid_s
    if left.is_rough then
        all = { low_s = all.low_s * (1 - ROUGH_SHARE), high_s = all.high_s * (1 + ROUGH_SHARE) }
    end
    return { model_version = answer.version, weights_version = answer.weights_version, source = answer.source,
        p_stop = answer.p_stop,
        target_xp = left.target_xp, words_left = math.floor(left.words + 0.5),
        pages_left = math.ceil(left.pages), mid_s = mid_s,
        pace_s_per_word = (left.blank or 0) == 0 and mid_s / left.words or nil,
        low_s = math.max(0, all.low_s - gone_s), high_s = math.max(0, all.high_s - gone_s),
        sitting_elapsed_s = now.sitting_elapsed_s }, left, answer.learning
end

-- On the page the book opened on, while its chapter is being counted: that the speed
-- is still being learned is known without it. In a PDF nobody knows yet whether there
-- will be a line at all.
function Display:is_learning_first(now)
    if not self.is_first or not self.ui.rolling or not self.predictor:has_work(now.page) then return false end
    local answer = self.recorder:ask_model({ words = 1, pages = 1, words_after = 0, pages_after = 0 })
    return answer ~= nil and answer.learning == true
end

-- The page a book opens on was drawn before there was a line for it. Once there is
-- something to say the line is drawn again; not under a window, but when that goes away.
function Display:say_first()
    if not self.is_first or self:is_off() then return end
    if self.recorder:window_on_top() then
        self.is_covered = true
        return
    end
    local now = self.recorder:now()
    if not now or now.is_asleep or not now.model then return end
    local kept = self.kept
    if self:work_out() then
        if self.text and self.text == kept then self.awaits_paint = false else self:draw() end
        self:log_shown()
    end
    -- One answer is enough: this isn't a clock.
    if self.predictor:left(now.page) or not self.predictor:has_work(now.page) then self.is_first = false end
    if self.is_first and not self.text then return end
    self.kept = nil
    if kept and not self.text then
        self:set_page_line()
        self:draw()
    end
end

-- For who asks when the book is opened: the time to the end of the chapter, or true if it isn't
-- known yet but will be in a moment. No time where the line on the page wouldn't say one either.
function Display:chapter_left()
    local now = not self:is_off() and self.recorder:now()
    if not now or not now.model or is_lost(now) or backmatter.here(self.ui, now.page) ~= "chapter" then return nil end
    local facts, left, learning = self:estimate(now)
    if facts and not learning then
        local line = eta.chapter_line({ mid_s = facts.mid_s, low_s = facts.low_s, high_s = facts.high_s })
        return line.key == "left" and { left_s = facts.mid_s, is_book = left.is_book } or nil
    end
    return not facts and not self:is_learning_first(now) and self.predictor:has_work(now.page) or nil
end

function Display:looks_for_stops()
    return self.ahead ~= nil and display.place() == "page" and display.wants_stops() and not self:is_off()
end

-- Nothing is read ahead where even the shortest of these lines doesn't fit, as with two
-- pages side by side. Asked once for each page: the status bar may come and go.
function Display:has_room_for_stops(now)
    local text = self.text or words_for({ key = "left", minutes = 9 })
    local at = now.page .. " " .. tostring(now.signature) .. " " .. text
    if self.room_at ~= at then
        self.room_at = at
        self.has_room = self.page_line ~= nil
            and self.page_line:has_room(text, words_with_stop(text, { minutes = 1 }))
    end
    return self.has_room
end

-- The next good place to stop, with the time to it. nil: none, or the chapter ends soon after
-- it: that is a better one.
function Display:next_stop(now, facts)
    if not self:looks_for_stops() then return nil end
    local place = self.ahead:stop(now.page, now.signature)
    if not place then return nil end
    local words, pages = self.predictor:ahead(now.page, place.page)
    local on_page = self.predictor.units[place.page]
    -- A page that hasn't been counted, or was left out.
    if not on_page or pages ~= place.page - now.page then return nil end
    local step = self.ui.document:getVisiblePageNumberCount()
    words, pages = words + place.share * on_page, (pages + place.share) / step
    if words <= 0 then return nil end
    local answer = self.recorder:ask_model({ words = words, pages = pages, blank = 0, blank_share = 0 })
    local mid_s = answer and answer.all.mid_s - now.page_elapsed_s
    if not mid_s or facts.mid_s - mid_s < constants.defaults.STOP_REST_S then return nil end
    local is_here = place.page < now.page + step
    local line = eta.chapter_line({ mid_s = math.max(1, mid_s) })
    if not is_here and line.key ~= "left" then return nil end
    return { id = place.id, page = place.page, share = place.share, is_here = is_here, minutes = not is_here and line.minutes or nil, row = { kind = "stop",
        model_version = place.version, weights_version = place.weights_version,
        words_left = math.floor(words + 0.5), pages_left = math.ceil(pages), mid_s = math.max(1, mid_s),
        shown_key = is_here and "here" or "left", shown_value = not is_here and line.minutes or nil } }
end

-- why: how the page was entered. True if the line says something else.
function Display:work_out(why)
    local before, more = self.stop, false
    self.stop = nil
    local is_new = self:work_out_chapter(why)
    local now = self.stop
    if (before and before.id) ~= (now and now.id) or before and before.minutes ~= now.minutes then
        more = true
        self:set_page_line()
    end
    return is_new or more
end

-- On the title page, the list of contents and the like. Not on the last of them.
function Display:show_front(now, stop)
    local doc = self.ui.document
    local pages = doc:getTotalPagesLeft(now.page) - doc:getTotalPagesLeft(stop)
    pages = math.ceil(pages / (self.ui.rolling and doc:getVisiblePageNumberCount() or 1))
    local is_new = self:show(pages > 1 and { key = "front", pages = pages } or { key = "none" })
    -- No estimate, so nothing for the log.
    self.unlogged = nil
    return is_new
end

function Display:work_out_chapter(why)
    local now = self.recorder:now()
    if self:is_off() or not now or not now.model or is_lost(now) then
        return self:show({ key = "none" })
    end
    self.predictor:layout(now.signature)
    goal.settle(self, now, why == "forward")
    local kind, stop = backmatter.here(self.ui, now.page)
    self.is_part = kind == "part"
    if kind == "skip" and not self.goal then return self:show_front(now, stop) end
    local facts, left, learning = self:estimate(now)
    if facts then
        local line = eta.chapter_line({ mid_s = facts.mid_s, low_s = facts.low_s, high_s = facts.high_s,
            learning = learning, is_last_page = left.is_last_page })
        local to_goal = not learning and display.place() == "page" and goal.line(self, now, facts) or nil
        self.stop = not to_goal and line.key == "left" and self:next_stop(now, facts) or nil
        return self:show(line, left.is_book, facts, to_goal)
    end
    if why == "rerender" and self.text and self.goal then return false end
    if why == "rerender" and self.text then
        -- Laid out again: the words are the same, they only need counting anew. But
        -- this may not be the last page any more.
        if self.line.key ~= "last_page" then return false end
        return self:show({ key = "left", minutes = self.line.minutes }, self.is_book)
    end
    if self:is_learning_first(now) then return self:show({ key = "learning" }) end
    return self:show({ key = "none" })
end

-- The log --------------------------------------------------------------------------

-- Spaces may be drawn as thinner ones, or as our firm ones.
local function without_spaces(text)
    return (text:gsub("\u{200A}", ""):gsub("\u{00A0}", ""):gsub("%s", ""))
end

-- Whether our text is on the screen, as far as KOReader knows.
function Display:is_visible()
    if not self.text then return false end
    local top = self.recorder:window_on_top()
    if top and top.covers_fullscreen then return false end
    return self:is_drawn()
end

-- The same, but there may be a window on top.
function Display:is_drawn()
    if display.place() == "page" then
        local place = self.page_line and self.page_line:where()
        return place ~= nil and not place.cut
    end
    if display.place() == "header" then return self:has_header() end
    local footer = self.ui.view.footer
    if not self.ui.view.footer_visible or not footer.footer_text then return false end
    -- What was really written there: it may be another item's turn, or cut off.
    local drawn = footer.footer_text:getFittedText()
    return without_spaces(drawn or ""):find(without_spaces(self.text), 1, true) ~= nil
end

-- Each place once, when it is first named: whether people do stop there is worth knowing.
function Display:log_stop()
    local stop = self.stop
    if not stop or self.logged_stops[stop.id] or self.awaits_paint or not self.page_line
            or self.page_line.text ~= words_with_stop(self.text, stop) then return end
    self.logged_stops[stop.id] = true
    local row = self.recorder:stamp(stop.row)
    row.shown_text, row.visible = self.page_line.text, self:is_visible()
    self.recorder:add_prediction(row)
end

function Display:log_shown()
    local row = self.unlogged
    self.unlogged = nil
    if not row then return end
    -- Someone may turn on, or close the book, before the page was drawn.
    row.visible = not self.awaits_paint and not self.is_unseen and self:is_visible()
    self.recorder:add_prediction(row)
end

-- KOReader's own estimate, by the rule of its status bar.
function Display:log_koreader()
    local page = self.chapter_start
    self.chapter_start = nil
    local statistics = self.ui.statistics
    local average = page and statistics and statistics.settings and statistics.settings.is_enabled
        and tonumber(statistics.avg_time)
    if not average or average ~= average or average <= 0 then return end
    local now = self.recorder:now()
    local facts = now and now.model and not is_lost(now) and self:estimate(now) or {}
    facts.kind, facts.koreader_avg_time = "koreader_chapter", average
    facts.koreader_pages_left = self.ui.toc:getChapterPagesLeft(page, true)
        or self.ui.document:getTotalPagesLeft(page)
    self.recorder:add_prediction(self.recorder:stamp(facts))
end

-- What the recorder tells -------------------------------------------------------------

function Display:turned(entered_by, page)
    self.is_first, self.kept = false, nil
    if not self.text then self:set_page_line() end
    UIManager:unschedule(self.on_count)
    self.predictor:turned()
    self.chapter_start = nil
    -- One of a page that was never drawn.
    self:log_shown()
    -- The profile asks for the pages known, line or not: none of another layout.
    self.predictor:layout(self.recorder.signature)
    if self:is_off() then return self.text and self:clear() end
    if page and (entered_by == "forward" or entered_by == "jump") and self.ui.toc
            and self.ui.toc:isChapterStart(page) then
        self.chapter_start = page
    end
    -- KOReader's bar has its text for this page already, with our old line.
    if self:work_out(entered_by) then self:set_bar() end
end

-- A small step in scroll mode: the page is about to be drawn there.
function Display:scrolled()
    self:log_shown()
    if not self:is_off() and self:work_out() then self:set_bar() end
end

function Display:woke()
    self.predictor:woke()
    if self:is_off() then return end
    self:log_shown()
    if not self:work_out() then return end
    if self.recorder.is_painting then
        -- Too late for this drawing of the page.
        self:set_bar()
        self.is_stale = true
    else
        -- KOReader has just drawn, but it isn't on the screen yet: both go there
        -- together.
        self:draw()
        self.awaits_paint = true
    end
end

function Display:painted()
    if self:is_off() then return end
    self:attach()
    if self.is_stale then self:draw() end
    self.awaits_paint = false
    self:log_shown()
    self:log_stop()
    self:log_koreader()
    self:say_first()
    self:ask_once()
    self:count_later(REST_S)
end

-- The page on screen: known without counting ahead.
function Display:counted(page, units) self.predictor:note(page, units) end

function Display:uncovered()
    self:say_first()
    self:ask_once()
end

function Display:asleep()
    UIManager:unschedule(self.on_count)
end

-- No recording any more: the book is closed, it was switched off, or there were
-- too many errors, perhaps right here.
function Display:stopped(is_closing)
    pcall(self.log_shown, self)
    if is_closing then pcall(self.keep, self) end
    self:clear()
    if self.page_line then
        if not is_closing then self.page_line:redraw() end
        self.page_line:free()
    end
    self.page_line = nil
    self:give_back(is_closing)
end

function Display:clear()
    UIManager:unschedule(self.on_count)
    UIManager:unschedule(self.on_uncovered)
    self.text, self.unlogged, self.chapter_start, self.kept, self.stop = nil, nil, nil, nil, nil
    self.line = { key = "none" }
    if self.ahead then self.ahead:forget() end
    self:set_page_line()
end

-- After an error of ours: nothing is better than something wrong.
function Display:failed()
    local had_text = (self.text or self.kept) ~= nil
    self:clear()
    if had_text then self:draw() end
end

-- Counting ------------------------------------------------------------------------------

function Display:count_later(seconds)
    UIManager:unschedule(self.on_count)
    local now = self.recorder:now()
    if not now or is_lost(now) or self:is_off() then return end
    if not now.model then
        -- After an update the old pages are read again, which takes some seconds.
        if self.is_first and self.tries < MODEL_TRIES then
            self.tries = self.tries + 1
            UIManager:scheduleIn(REST_S, self.on_count)
        end
        return
    end
    self.predictor:layout(now.signature)
    if self.predictor:has_work(now.page)
            or self:looks_for_stops() and self:has_room_for_stops(now)
            and self.ahead:has_work(now.page, now.language, now.signature) then
        UIManager:scheduleIn(seconds, self.on_count)
    end
end

function Display:count()
    local now = self.recorder:now()
    if not now or is_lost(now) or now.is_asleep then return end
    if not now.model then return self:count_later(REST_S) end
    self.predictor:layout(now.signature)
    -- The chapter's time first. What is found here is said from the next page turn on.
    if not self.predictor:has_work(now.page) and (self.has_told or not self.is_first) then
        if self:looks_for_stops() and self:has_room_for_stops(now)
                and self.ahead:slice(now.page, now.language, now.signature) then
            UIManager:scheduleIn(BREAK_S, self.on_count)
        end
        return
    end
    local more, done = self.predictor:slice(now.page, now.language)
    if done then self.recorder:add_perf("count_chapter", done.ms, done.worst_ms, done.units) end
    if more then UIManager:scheduleIn(BREAK_S, self.on_count) end
    if self.is_first and (done or not more) then
        self.has_told = not more
        self:uncovered()
    end
    if not more then self:count_later(REST_S) end
end

-- KOReader's bar ----------------------------------------------------------------------------

local function has_item(list, item)
    for _i, value in ipairs(list or {}) do
        if value == item then return true end
    end
    return false
end

local ITEM = "additional_content"

-- Of KOReader's item that holds the text of plugins, when one is shown at a time.
local function is_item(footer, mode)
    return mode ~= nil and footer.mode_index[mode] == ITEM
end

local function item_mode(footer)
    for mode, name in pairs(footer.mode_index) do
        if name == ITEM then return mode end
    end
end

-- KOReader goes to the first item when the list of items changes. The reader had
-- chosen one, or none. If it is gone now it is the one they had before, else the
-- first one is right.
local function keep_item(footer, change, before)
    local mode = footer.mode
    change()
    if footer.settings.all_at_once or footer.mode == mode then return end
    local function is_there(candidate)
        return candidate and (candidate == footer.mode_list.off or footer.settings[footer.mode_index[candidate]])
    end
    footer:applyFooterMode(is_there(mode) and mode or is_there(before) and before or nil)
end

-- Where the line stands now. Can be called at any time.
function Display:attach(wanted)
    if not self.page_line then
        self.page_line = page_line.new(self.ui, function(event) self.recorder:tell(event) end,
            function() self:before_paint() end)
        self:set_page_line()
    end
    if display.place() == "bar" then self:attach_to_bar(wanted) end
    if display.place() == "header" then self:attach_to_header() end
end

-- KOReader's top bar, which its renderer draws with the page: only in books such as EPUB.
function Display:attach_to_header()
    local header = self.ui.rolling and self.ui.crelistener
    if not header or not header.addAdditionalHeaderContent or not header.additional_header_content
            or has_item(header.additional_header_content, self.content) then
        return
    end
    header:addAdditionalHeaderContent(self.content)
end

function Display:leave_header()
    local header = self.ui.crelistener
    if not header or not has_item(header.additional_header_content, self.content) then return end
    header:removeAdditionalHeaderContent(self.content)
    -- It may be too late for that: the book is being closed.
    pcall(self.set_header, self, true)
end

function Display:has_header()
    local header = self.ui.rolling and self.ui.crelistener
    return header and has_item(header.additional_header_content, self.content)
        and self.ui.document.configurable.status_line == 0 and self.ui.view.view_mode == "page" or false
end

-- What the top bar says from the next drawing on; is_now: that is at once.
function Display:set_header(is_now)
    local header = self.ui.crelistener
    if not header or not header.updatePageInfoOverride then return end
    header:updatePageInfoOverride(self.ui:getCurrentPage())
    if is_now and header.updateHeader then header:updateHeader() end
end

-- KOReader ended without closing the book while ours was in its bar, perhaps before
-- there was a line on the page. In and out again leaves the bar as it was.
function Display:restore_bar()
    self:attach_to_bar()
    self:give_back()
    save("line_undo", nil)
    save("line_in_view", nil)
end

--[[
What we keep in our own settings about KOReader's bar:
    line_undo      { content, mode }: its settings before ours was added. There only
                   while it is, or after a crash
    line_unticked  the reader has taken plugin texts out of the bar in KOReader's menu
    line_in_view   our item was the one on show when the last book was closed
wanted: the reader has just chosen the bar.
]]
function Display:attach_to_bar(wanted)
    local footer = self.ui.view.footer
    if not footer or not footer.addAdditionalFooterContent or footer.settings.disabled
            or has_item(footer.additional_footer_content, self.content) then
        return
    end
    local bar, is_alone = footer.settings, footer.additional_footer_content[1] == nil
    local undo = settings().line_undo
    if type(undo) ~= "table" then undo = nil end
    if undo and bar[ITEM] == false and undo.content ~= false then
        -- KOReader ended without closing the book, after the item was taken out.
        save("line_unticked", true)
        save("line_undo", nil)
        undo = nil
    end
    if settings().line_unticked then
        -- It may be ticked again. With other plugins there it was probably one of them.
        if not wanted and not (bar[ITEM] and is_alone) then return end
        save("line_unticked", nil)
    end
    if not undo then
        local mode = G_reader_settings:readSetting("reader_footer_mode")
        undo = { mode = not is_item(footer, mode) and mode or nil }
        -- The others see to their own.
        if is_alone then undo.content = bar[ITEM] end
        save("line_undo", undo)
    end
    keep_item(footer, function() footer:addAdditionalFooterContent(self.content) end)
    if settings().line_in_view then
        save("line_in_view", nil)
        if not bar.all_at_once or not self.ui.view.footer_visible then self:switch_to_item() end
    end
end

-- As if the reader had tapped round to it.
function Display:switch_to_item()
    local footer = self.ui.view.footer
    footer:applyFooterMode(item_mode(footer))
    G_reader_settings:saveSetting("reader_footer_mode", footer.mode)
end

-- Can be called at any time and more than once.
function Display:give_back(is_closing)
    self:leave_header()
    local footer = self.ui.view.footer
    if not footer or not has_item(footer.additional_footer_content, self.content) then return end

    local bar, undo, is_hidden_again = footer.settings, settings().line_undo, false
    if type(undo) ~= "table" then undo = {} end
    local saved_mode = G_reader_settings:readSetting("reader_footer_mode")
    local function remove()
        local value = bar[ITEM]
        footer:removeAdditionalFooterContent(self.content)
        if footer.additional_footer_content[1] == nil then
            -- KOReader's menu makes it false. That is the reader's choice and stays.
            if value then bar[ITEM] = undo.content else bar[ITEM] = value end
            -- Without us the item would be empty, and with it the whole bar.
            -- And a bar that shows everything was hidden until we brought it up.
            if is_item(footer, saved_mode) and (not bar.all_at_once or undo.mode == footer.mode_list.off) then
                save("line_in_view", true)
                is_hidden_again = bar.all_at_once
                if undo.mode then
                    G_reader_settings:saveSetting("reader_footer_mode", undo.mode)
                else
                    G_reader_settings:delSetting("reader_footer_mode")
                end
            end
        end
        if value == false then save("line_unticked", true) end
        save("line_undo", nil)
    end
    if is_closing then return remove() end
    keep_item(footer, function()
        remove()
        footer:set_has_no_mode()
        footer:updateFooterTextGenerator()
    end, undo.mode)
    if is_hidden_again then
        footer:applyFooterMode(undo.mode)
        footer:onUpdateFooter(true)
    end
    footer:maybeUpdateFooter()
end

-- For a page that is about to be drawn.
function Display:set_bar()
    if display.place() == "bar" and self.ui.view.footer then self.ui.view.footer:onUpdateFooter() end
    if self:has_header() then self:set_header() end
end

-- On a page that is there already.
function Display:draw()
    self.is_stale, self.awaits_paint = false, false
    if display.place() == "bar" then
        self.ui:handleEvent(Event:new("RefreshAdditionalContent"))
    elseif display.place() == "header" then
        if self:has_header() then self:set_header(true) end
    elseif self.page_line then
        self.page_line:redraw()
    end
end

-- KOReader's bar came or went, and has only drawn itself.
function Display:bar_changed()
    if self.page_line and self.text and display.place() == "page" then self.page_line:redraw(true) end
end

-- The reader's choice ------------------------------------------------------------------------

--[[
Why our text can't be seen in KOReader's bar:
    "tap"     it shows one item at a time, and another one now
    "full"    it shows all items, and ours didn't fit
    "hidden"  it is off
    "disabled"  KOReader doesn't make one at all, by a setting that no menu has
    "header"  it is to be in the top bar, and there is none
nil: it can be seen, or plugin texts were taken out in KOReader's menu.
]]
function Display:obstacle()
    if display.place() == "header" then return not self:has_header() and "header" or nil end
    local view, footer = self.ui.view, self.ui.view.footer
    local bar = footer.settings
    if bar.disabled then return "disabled" end
    if not bar[ITEM] then return nil end
    if not view.footer_visible then return "hidden" end
    if self:is_drawn() then return nil end
    if bar.all_at_once then return "full" end
    return not is_item(footer, footer.mode) and "tap" or nil
end

local function say(key)
    return require("readingprofile_phrases").text(key, nil, _.env())
end

function Display:show_item()
    self:switch_to_item()
    self.ui.view.footer:onUpdateFooter(true)
    self.ui.view.footer:rescheduleFooterAutoRefreshIfNeeded()
end

function Display:explain(obstacle)
    if obstacle == "header" then
        UIManager:show(InfoMessage:new{ text = say("ask.no_header"), flush_events_on_show = true })
        return
    end
    -- A tap meant for the page must not answer it.
    if obstacle == "tap" or obstacle == "hidden" then
        local is_off = obstacle == "hidden"
        UIManager:show(ConfirmBox:new{
            text = say(is_off and "ask.bar_is_off" or "ask.hidden_bar"),
            ok_text = say(is_off and "ask.turn_on" or "ask.show"),
            cancel_text = say("ask.not_now"),
            ok_callback = function() self.recorder:tell("show_item") end,
            flush_events_on_show = true,
        })
        return
    end
    UIManager:show(InfoMessage:new{
        text = obstacle == "full"
            and _("The status bar is too full for your chapter time. Take an item out in the Status bar menu.")
            or _("The status bar is off, so your chapter time can't show. Turn the bar on, or choose “Under the text” in Reading profile > Time left in the chapter."),
        flush_events_on_show = true,
    })
end

local function is_off(obstacle) return obstacle == "hidden" or obstacle == "disabled" or obstacle == "header" end

-- "room": the margin under the text is too small. "kind": a PDF has none that we know of.
-- "scroll": nor has continuous view. nil also while there is nothing to say.
function Display:no_room()
    if display.place() ~= "page" then return nil end
    local none = self:has_no_margin()
    if none then return none end
    if not self.page_line or not self.text then return nil end
    local place, why = self.page_line:where()
    return not place and why == "room" and why or nil
end

-- Once, on a page of a book.
function Display:say_no_room()
    local why = self:no_room()
    if not why or settings()[TOLD[why]] then return end
    save(TOLD[why], true)
    -- From now on no page of this book makes a new text.
    if why ~= "room" then self:clear() end
    UIManager:show(ConfirmBox:new{
        text = say(why == "room" and "ask.no_room" or why == "kind" and "ask.no_margin" or "ask.no_page"),
        ok_text = say("ask.use_bar"),
        cancel_text = say("ask.not_now"),
        ok_callback = function() self.recorder:tell("set_place", "bar") end,
        flush_events_on_show = true,
    })
end

-- Once, when there is something to show for the first time. Not if it is on screen.
-- Without a bar at all "Learning your reading speed" is reason enough: else nothing would say
-- that the plugin is there.
function Display:ask_once()
    if not self.text or self.recorder:window_on_top() then return end
    if display.place() == "page" then return self:say_no_room() end
    if settings().line_hint or display.place() == "off" then return end
    local obstacle = self:obstacle()
    if self.line.key == "learning" and not is_off(obstacle) then return end
    if not obstacle and not self:is_drawn() then return end
    save("line_hint", true)
    if obstacle then self:explain(obstacle) end
end

-- Also when it is chosen already: that brings the question back.
function Display:set_place(place)
    local is_new = place ~= display.place()
    if is_new then
        self:log_shown()
        self:give_back()
        self:clear()
        -- The line on the page goes, if there was one.
        if display.place() == "page" then self:draw() end
        save("line_in_view", nil)
        display.save_place(place)
    end
    if place == "off" then return end
    self:attach(true)
    if is_new then
        if self:work_out() then self:draw() end
        self:log_shown()
        self:count_later(REST_S)
    elseif self.text then
        self:draw()
    end
    if place == "page" then
        for _i, told in pairs(TOLD) do save(told, nil) end
        if self.text then self:say_no_room() end
        return
    end
    local obstacle = self.text and self:obstacle()
    if self.text and (self.line.key ~= "learning" or is_off(obstacle)) then
        save("line_hint", true)
        if obstacle then self:explain(obstacle) end
    else
        -- Nothing to show yet. It is asked when there is.
        save("line_hint", nil)
    end
end

function Display:set_align(align)
    display.save_align(align)
    self:set_page_line()
    if display.place() == "page" then self:draw() end
end

-- Where the reader wants to stop, from goal.ahead; nil: nowhere.
function Display:set_goal(place)
    local now = self.recorder:now()
    if not now then return end
    goal.keep(self, now, place)
    if self:work_out() then self:draw() end
    self:log_shown()
end

function Display:set_stops(is_on)
    save("stops", is_on)
    if self.ahead and not is_on then self.ahead:forget() end
    if self:work_out() then self:draw() end
    self:count_later(REST_S)
end

return display
