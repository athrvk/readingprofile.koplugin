-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Where the scene began in which a book was left: for a reader who comes back after some days.

    s = scene.new(ui, language)      a search in the open book, nothing is read yet
    s:slice() -> more                works for less than SLICE_MS. Raises if anything is wrong
    s:result() -> nil | { kind, page, pages }
        kind    "break"     a break is printed before it
                "net"       in English books: the net is sure that a scene begins there. There may
                            be a later one that it isn't sure of
                "chapter"   the chapter begins there, and nothing of the above comes after it
        page    where it begins, before the page in view; pages: how many pages ago

Only pages before the one in view are named, and they are looked for in its chapter only. Nothing if
another scene begins on the page in view. Nothing of the
text is kept or written down. Not in a PDF, in a book that scrolls, in one with hidden parts, or
while KOReader lays the book out in parts.
]]

local time = require("ui/time")
local ahead = require("readingprofile_ahead")
local constants = require("readingprofile_constants")
local scroll = require("readingprofile_scroll")

local C = constants.defaults

-- Nobody goes back further than this, in pages and, about 2,000 words, in bytes of English.
local MOST_PAGES, MOST_BYTES = 10, 12000
-- Read at most in pages, where there is little text on each.
local MOST_READ = 3 * MOST_PAGES
-- Read before that, in bytes: the net has to know what went before.
local BYTES_BEFORE = 4000
-- One step that takes this long holds up the reader.
local STALL_MS = 500

local scene = {}

local Scene = {}
Scene.__index = Scene

local function can_read(ui, page)
    local doc = ui.document
    local display = ui.readingprofile and ui.readingprofile.display
    -- Reading the text of a page takes long in this book.
    if display and display.predictor and display.predictor.is_dear then return false end
    return ui.rolling ~= nil and page > 1 and page < doc:getPageCount() and not scroll.is_on(ui)
        and not doc:hasHiddenFlows()
        and not (doc.getPartialRerenderingsCount and doc:getPartialRerenderingsCount() > 0)
end

function scene.new(ui, language)
    local page, toc = ui:getCurrentPage(), ui.toc
    local self = setmetatable({ ui = ui, doc = ui.document, page = page, first = page, bytes = 0,
        language = (language or ""):lower():match("^%a+") }, Scene)
    if not can_read(ui, page) or toc:isChapterStart(page) then
        self.is_done = true
        return self
    end
    self.chapter = toc:getPreviousChapter(page)
    self.count, self.xp = self.doc:getPageCount(), self.doc:getPageXPointer(page)
    return self
end

-- One page further back, until there is enough or the chapter begins.
function Scene:go_back()
    local text = ahead.text_of(self.doc, self.doc:getPageXPointer(self.first - 1), self.doc:getPageXPointer(self.first))
    self.first, self.bytes = self.first - 1, self.bytes + #text
    if self.first == (self.chapter or 1) or self.bytes >= MOST_BYTES + BYTES_BEFORE
            or self.page - self.first >= (self.language == "en" and MOST_READ or MOST_PAGES) then
        self.part = { first = self.first, last = self.page, next_page = self.first, starts = {}, xps = {},
            language = self.language }
    end
end

-- True while there is more to do.
function Scene:step()
    if self.is_done then return false end
    local part = self.part
    if not part then
        self:go_back()
    elseif part.next_page then
        ahead.find_page(self, part)
    elseif self.language == "en" and ahead.load_step() then
        return true
    elseif not part.stretch then
        ahead.split(self, part)
    else
        self.is_done = not part.stretch:step(#part.from)
    end
    return not self.is_done
end

function Scene:slice()
    -- In another layout the pages found so far are wrong.
    if not self.is_done and (self.doc:getPageCount() ~= self.count or self.doc:getPageXPointer(self.page) ~= self.xp) then
        self.is_done, self.part = true, nil
        return false
    end
    local began = time.now()
    local before, dearest = began, 0
    while true do
        local work_s = os.clock()
        if not self:step() then return false end
        if (os.clock() - work_s) * 1000 > STALL_MS then error("too slow") end
        local now = time.now()
        dearest, before = math.max(dearest, time.to_ms(now - before)), now
        -- Another one like these has to fit.
        if time.to_ms(now - began) + dearest > C.SLICE_MS then return true end
    end
end

function Scene:result()
    local part = self.is_done and self.part
    if not part or not part.stretch then return nil end
    local stretch, at = part.stretch, part.starts[self.page]
    local sure = stretch.model.sure or math.huge
    local kind, page = self.chapter and part.first == self.chapter and "chapter", part.first
    for i = 2, #part.from do
        if stretch.breaks[i] or (stretch.scores[i] or -math.huge) >= sure then
            -- On the page in view the next one begins: nobody has to go back.
            if part.from[i] >= at then return nil end
            kind, page = stretch.breaks[i] and "break" or "net", ahead.page_of(part, part.from[i])
        end
    end
    local pages = self.page - page
    if not kind or pages < 1 or pages > MOST_PAGES then return nil end
    return { kind = kind, page = page, pages = pages }
end

return scene
