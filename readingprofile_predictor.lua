-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
How many units are left to the end of the chapter, and whether a page is its last.
Counts the pages ahead and a few before, some at a time, and answers at once from
what it has counted.

    p = predictor.new(ui, recorder)      recorder: gives the text of PDF pages
    p:layout(signature)                  another one: every page is counted anew, unless these
                                         pages were counted before: see `kept`
    p:left(page, from, to) -> nil | { words, pages, words_after, pages_after, target_xp, is_book, is_last_page,
                            blank, blank_after, blank_share, is_rough }
    p:turned()                           a page was turned: a rest from counting gets shorter
    p:ahead(page, stop) -> units, pages  what is known of the pages from one to before the other
    p:woke()                             after a sleep: the next slice isn't judged
    p:note(page, units)                  a page on screen that the recorder has counted
    p:has_work(page)                     whether slice() would find something to do
    p:slice(page, language) -> more, done
                                         counts for less than SLICE_MS; done = a
                                         finished count { ms, worst_ms, units }, not
                                         for the few pages before

`words` and `pages` include `page`, the `_after` ones begin with the next.
from, to: in scroll mode, places as in readingprofile_scroll. `words` and `pages` count from
the first, the `_after` ones from the second, with parts of pages. A page's words are taken
to be spread evenly over it.
is_last_page: another chapter follows, and nothing of this one is on the next page.
What isn't certain is false.
`blank` and `blank_after`: how many of the pages have no text, in a PDF, a scan or a comic;
blank_share: of the whole chapter, as far as it was counted. In an e-book they are 0.
nil: not counted yet, or not to be told: an e-book without text, or inside a hidden section.

A book whose pages take too long to count gets a rest of some turns after every few of
them. From then on a page that hasn't been counted is taken for an average one, so that
the line doesn't go away: is_rough. In some books KOReader needs a second or more for a
single place, which can't be cut up: after a few such stalls nothing is counted ahead until
the book is opened again. The average is then that of the pages read as well.

Looking ahead only reads the document. KOReader's page, selection and list of
places stay as they are.
]]

local time = require("ui/time")
local classify = require("readingprofile_classify")
local constants = require("readingprofile_constants")
local textstats = require("readingprofile_textstats")

local C = constants.defaults

-- Pages counted before their cost is judged. The first ones of a book cost more: nothing
-- of it has been read from the disk yet.
local COST_PAGES = 15
-- As many dear ones without text in a row are a scan. A title page may have some.
local SCAN_PAGES = 3
-- The next page may cost as much as the dearest of this many: one with a table is seldom alone.
local DEAR_PAGES = 5
-- Page turns without counting when they took too long.
local REST_TURNS = 10
-- One slice of this much work holds up the reader. After so many of them, with no more than so
-- many slices between them, there are none until the book is opened again.
local STALL_MS, STALLS, STALL_SLICES = 500, 2, 500
-- Pages known by then, before they say anything about the others.
local FEW_PAGES = 5
-- Turning back this many pages finds them counted.
local PAGES_BACK = 10

-- Layouts to remember, of all books.
local MOST_KEPT = 6
-- Of so many the text of a chapter, too: that is what takes room.
local MOST_PARTS = 3
-- Two layouts with as many pages are the same if all these begin at the same places.
local LOOKED_AT = 12

local predictor = {}

--[[
What was worked out for the last layouts, the newest first: { key, units, part, broken, has_breaks },
the last three from readingprofile_ahead. It outlives the document, because KOReader opens a book
again by itself after a change of its look, and who tries another size often goes back. Not
KOReader's hash of a layout: it depends on the ones before.
]]
local kept = {}

local function key_of(doc, checksum)
    local count = doc:getPageCount()
    local parts = { checksum, count }
    for i = 1, LOOKED_AT do parts[#parts + 1] = doc:getPageXPointer(math.max(1, math.floor(count * i / LOOKED_AT))) end
    return table.concat(parts, " ")
end

local function remembered(key)
    local entry
    for i, one in ipairs(kept) do
        if one.key == key then entry = table.remove(kept, i) break end
    end
    entry = entry or { key = key, units = {} }
    table.insert(kept, 1, entry)
    kept[MOST_KEPT + 1] = nil
    for i = MOST_PARTS + 1, #kept do kept[i].part = nil end
    return entry
end

local Predictor = {}
Predictor.__index = Predictor

--[[
    signature  the layout that the page numbers below belong to
    units      [page] = units on it
    spills     [page] = units on it before the first chapter that begins there
    chains     [target] = the pages from somewhere in a chapter to its end:
               { pages, index = { [page] = place in pages }, target, target_xp, is_book,
                 after, suffix = { units from there on }, blank = { pages without text from there on } }
               target is the first page of the next chapter, or "end"
    open       the same for those that are being counted, without suffix
    costs      ms of the last pages counted
    rest       turns to wait before the next page is counted; nil: none
    is_dear    counting took too long once in this layout
    stalls     how many slices held up the reader; since_stall: slices since the last
    is_stopped no counting ahead any more in this opening of the book
    is_cold    the next slice may take long only because it is the first, also in a new layout
    next_xp    { page, its place }: the end of one page is where the next begins
    blank_run  how many of the last pages asked for their text had none, not in an e-book
    is_scan    asking takes long and brings nothing: the pages not asked yet are pictures, too
]]
function predictor.new(ui, recorder)
    local self = setmetatable({ ui = ui, doc = ui.document, recorder = recorder, costs = {},
        blank_run = 0, stalls = 0, since_stall = 0, is_cold = true, is_rolling = ui.rolling ~= nil }, Predictor)
    self:layout(nil)
    return self
end

function Predictor:layout(signature)
    if self.signature == signature and self.units then return end
    self.memory = nil
    local rolling = signature and self.is_rolling and self.ui.rolling
    -- While KOReader lays a book out in parts, its pages don't stay where they are.
    if rolling and self.recorder.checksum and (rolling.nb_partial_rerenderings or 0) == 0 then
        self.memory = remembered(key_of(self.doc, self.recorder.checksum))
    end
    -- The chapters are put together anew: the reader may have changed what counts as one.
    self.units = self.memory and self.memory.units or {}
    self.signature, self.spills, self.chains, self.open = signature, {}, {}, {}
    -- Other pages, other costs.
    self.costs, self.rest, self.is_dear, self.next_xp = {}, nil, self.is_stopped or false, nil
    self.is_cold = true
end

-- KOReader's next chapter. The second result is false in a book without any.
function Predictor:target(page)
    local toc = self.ui.toc
    local next_page = toc and toc:getNextChapter(page) or nil
    return next_page, toc ~= nil and #toc:getTocTicksFlattened(true) > 0
end

-- Where the first chapter on this page begins; nil if that isn't known, as in a PDF.
function Predictor:start_of(page)
    if not self.is_rolling then return nil end
    local toc = self.ui.toc
    -- The levels that KOReader's chapters leave out.
    local ignored = toc.toc_chapter_navigation_bind_to_ticks and toc.toc_ticks_ignored_levels or {}
    for _, item in ipairs(toc.toc or {}) do
        if item.page == page and item.xpointer and not ignored[item.depth] then return item.xpointer end
    end
    return nil
end

-- A chain with this page in it. Finished ones first: one that is being counted
-- again from an earlier page doesn't take them away.
function Predictor:chain(page)
    local target, has_chapters = self:target(page)
    local key = target or "end"
    local chain = self.chains[key]
    if chain and chain.index[page] then return chain end
    chain = self.open[key]
    if chain and chain.index[page] then return chain end
    if self.doc:getPageFlow(page) ~= 0 then return nil end
    chain = { pages = {}, index = {}, is_book = not has_chapters, key = key, target = target,
        ms = 0, worst_ms = 0, units = 0, borders = {} }
    local at = page
    while at and at > 0 and (not target or at < target) do
        chain.pages[#chain.pages + 1] = at
        chain.index[at] = #chain.pages
        at = self.doc:getNextPage(at)
    end
    if target then
        local start = self:start_of(target)
        chain.target_xp = start or self.is_rolling and self.doc:getPageXPointer(target) or nil
        chain.after = at and at > 0 and at or nil
        -- A chapter may end half way down the page on which the next one begins.
        if start and self.doc:getPageFlow(target) == 0 then table.insert(chain.borders, target) end
    end
    self.open[key] = chain
    return chain
end

function Predictor:count_text(text, language)
    return text and classify.units(textstats.count(text, language)) or 0
end

function Predictor:count_range(from, to, language)
    -- The method of the class: the one of the document would also throw away the
    -- drawn page.
    return self:count_text(require("document/credocument").getTextFromXPointers(self.doc, from, to), language)
end

-- Nothing has to be asked then.
function Predictor:has_pictures() return self.is_scan or self.recorder.is_pictures end

-- nil for the last page of a book: where its text ends can't be asked from afar.
function Predictor:count_page(page, language)
    if not self.is_rolling then
        if self:has_pictures() then return 0 end
        local units = self:count_text(self.recorder:pdf_text(page, true), language)
        self.blank_run = units == 0 and self.blank_run + 1 or 0
        return units
    end
    if page >= self.doc:getPageCount() then return nil end
    local known = self.next_xp
    local from = known and known[1] == page and known[2] or self.doc:getPageXPointer(page)
    self.next_xp = { page + 1, self.doc:getPageXPointer(page + 1) }
    return self:count_range(from, self.next_xp[2], language)
end

-- Adds up what has been counted, from the end to the front.
function Predictor:finish(chain)
    local suffix = { [#chain.pages + 1] = chain.target and self.spills[chain.target] or 0 }
    local blank = { [#chain.pages + 1] = 0 }
    for i = #chain.pages, 1, -1 do
        local units = self.units[chain.pages[i]]
        suffix[i] = suffix[i + 1] + (units or 0)
        blank[i] = blank[i + 1] + (not self.is_rolling and units == 0 and 1 or 0)
    end
    chain.suffix, chain.blank = suffix, blank
    self.chains[chain.key], self.open[chain.key] = chain, nil
end

-- Whether the last n pages took too long, by the one in the middle.
function Predictor:is_slow(n)
    if #self.costs < n then return false end
    local sorted = {}
    for i = #self.costs - n + 1, #self.costs do sorted[#sorted + 1] = self.costs[i] end
    table.sort(sorted)
    return sorted[math.ceil(n / 2)] > C.COUNT_BUDGET_MS
end

-- By the work done, not by the clock: a busy device or a slow disk isn't the book's fault.
function Predictor:judge(work_s)
    local is_cold = self.is_cold
    self.is_cold = false
    if is_cold then return end
    self.since_stall = self.since_stall + 1
    if work_s * 1000 <= STALL_MS then return end
    self.stalls = self.since_stall <= STALL_SLICES and self.stalls + 1 or 1
    self.since_stall = 0
    if self.stalls >= STALLS then self.is_stopped, self.is_dear = true, true end
end

function Predictor:woke() self.is_cold = true end

function Predictor:note(page, units)
    if self.units and self.units[page] == nil then self.units[page] = units end
end

function Predictor:is_too_slow()
    if self:has_pictures() then return false end
    if self.is_stopped then return true end
    if self.rest then return true end
    if self.blank_run >= SCAN_PAGES and self:is_slow(SCAN_PAGES) then
        self.is_scan = true
        return false
    end
    if not self:is_slow(COST_PAGES) then return false end
    self.rest, self.is_dear, self.costs = REST_TURNS, true, {}
    return true
end

function Predictor:turned()
    self.rest = self.rest and self.rest > 1 and self.rest - 1 or nil
end

-- The first thing in a chain that hasn't been counted: a page, or a page of which
-- only the part before the new chapter is wanted (second result).
function Predictor:next_piece(chain)
    local i = chain.done or 1
    while chain.pages[i] and self.units[chain.pages[i]] ~= nil do i = i + 1 end
    chain.done = i
    if chain.pages[i] then return chain.pages[i], false end
    for _, page in ipairs(chain.borders) do
        if not self.spills[page] then return page, true end
    end
    return nil
end

-- For turning back: of each chapter in the pages just before, the first of them.
function Predictor:pages_before(page)
    local starts, last_key = {}, self:target(page) or "end"
    for _ = 1, PAGES_BACK do
        page = self.doc:getPrevPage(page)
        if not page or page <= 0 or self.doc:getPageFlow(page) ~= 0 then break end
        local key = self:target(page) or "end"
        if key ~= last_key or not starts[1] then starts[#starts + 1] = page end
        starts[#starts], last_key = page, key
    end
    return starts
end

-- This chapter first, then the one after it, so that its first page has a line.
-- The pages before come last.
function Predictor:open_chain(page)
    local chain = self:chain(page)
    if not chain or not chain.suffix then return chain end
    local after = chain.after and self:chain(chain.after)
    if after and not after.suffix then return after end
    for _, start in ipairs(self:pages_before(page)) do
        chain = self:chain(start)
        if chain and not chain.suffix then
            chain.is_before = true
            return chain
        end
    end
    return nil
end

function Predictor:has_work(page)
    return not self:is_too_slow() and self:open_chain(page) ~= nil
end

function Predictor:slice(page, language)
    if self:is_too_slow() then return false end
    local began = os.clock()
    local more, done = self:count_some(page, language)
    self:judge(os.clock() - began)
    return more and not self.is_stopped, done
end

function Predictor:count_some(page, language)
    local chain = self:open_chain(page)
    if not chain then return false end
    local began = time.now()
    local before = began
    repeat
        local piece, is_border = self:next_piece(chain)
        if not piece then break end
        chain.has_counted = true
        if is_border then
            local units = self:count_range(self.doc:getPageXPointer(piece), self:start_of(piece), language)
            self.spills[piece] = units
            chain.units = chain.units + units
        else
            local units = self:count_page(piece, language)
            -- false: counted as far as it can be.
            self.units[piece] = units or false
            chain.units = chain.units + (units or 0)
        end
        local now = time.now()
        local cost = time.to_ms(now - before)
        before = now
        if not is_border then
            table.insert(self.costs, cost)
            if #self.costs > COST_PAGES then table.remove(self.costs, 1) end
        end
        for i = math.max(1, #self.costs - DEAR_PAGES + 1), #self.costs do cost = math.max(cost, self.costs[i]) end
        -- Another one like these has to fit.
    until not (self.is_rolling or self:has_pictures()) or time.to_ms(now - began) + cost > C.SLICE_MS
    local ms = time.to_ms(before - began)
    chain.ms, chain.worst_ms = chain.ms + ms, math.max(chain.worst_ms, ms)
    if self:next_piece(chain) then return not self:is_too_slow() end
    self:finish(chain)
    return self:open_chain(page) ~= nil,
        chain.has_counted and not chain.is_before and { ms = chain.ms, worst_ms = chain.worst_ms, units = chain.units } or nil
end

-- Every doubt means no. step: pages in view.
function Predictor:is_last(page, chain, step)
    if not self.is_rolling or not chain.target then return false end
    -- Else a chapter of one page, or of the two in view.
    if self.ui.toc:isChapterStart(page) then return false end
    -- With fewer pages than are in view, the next chapter begins on the right.
    return #chain.pages - chain.index[page] + 1 == step and self.spills[chain.target] == 0
end

-- What is known of the pages from this one on, up to but not including stop: units, pages.
function Predictor:ahead(page, stop)
    local sum, count = 0, 0
    for at, units in pairs(self.units) do
        -- A page of a PDF without text isn't an empty one: nobody knows how long it takes.
        if units and (units > 0 or self.is_rolling) and at >= page and at < stop then sum, count = sum + units, count + 1 end
    end
    return sum, count
end

-- An average page, of all that were counted: its units, the share without text, and how
-- many those are.
function Predictor:average()
    local sum, counted, blank = 0, 0, 0
    for _, units in pairs(self.units) do
        if units then sum, counted = sum + units, counted + 1 end
        if units == 0 and not self.is_rolling then blank = blank + 1 end
    end
    return sum / math.max(1, counted), blank / math.max(1, counted), counted
end

-- Units and pages without text from a page of a chain that isn't finished to its end.
function Predictor:rough_sum(chain, first)
    local average, blank, counted = self:average()
    if counted < (self.is_stopped and FEW_PAGES or COST_PAGES) then return 0, 0 end
    local all, without = 0, 0
    for i = first, #chain.pages do
        local units = self.units[chain.pages[i]]
        all = all + (units or average)
        without = without + (units and (units == 0 and not self.is_rolling and 1 or 0) or blank)
    end
    return math.floor(all + 0.5), math.floor(without + 0.5)
end

-- Units and pages without text from there to the end.
function Predictor:rest_of(chain, first, is_rough)
    if is_rough then return self:rough_sum(chain, first) end
    local words, pages = chain.suffix[first], chain.pages
    -- The last page of a book can't be counted, and is half full on average. By the average
    -- of all chapters: the last one may have no other page.
    if first <= #pages and self.units[pages[#pages]] == false then
        words = words + math.floor(self:average() / 2 + 0.5)
    end
    return words, chain.blank[first]
end

-- Units, pages and pages without text from a place in a chapter, in scroll mode.
function Predictor:rest_at(chain, place, is_rough)
    local page, count = math.floor(place + 1e-6) + 1, #chain.pages
    local i = chain.index[page]
    if not i then
        -- The chapter's last page is above this place. Its end may be on the page after that.
        local words, blank = self:rest_of(chain, count + 1, is_rough)
        return words, 0, blank
    end
    local share = math.min(1, page - place)
    local words, blank = self:rest_of(chain, i, is_rough)
    local words_below, blank_below = self:rest_of(chain, i + 1, is_rough)
    return words_below + share * (words - words_below), count - i + share, blank_below + share * (blank - blank_below)
end

function Predictor:left(page, from, to)
    local chain = self.chains[self:target(page) or "end"]
    local is_rough = false
    if self.is_dear and not (chain and chain.index[page]) then chain, is_rough = self:chain(page), true end
    local i = chain and (is_rough or chain.suffix) and chain.index[page]
    if not i then return nil end
    local words, blank = self:rest_of(chain, i, is_rough)
    if words <= 0 and blank == 0 then return nil end
    local count = #chain.pages
    local _, blank_in_all = self:rest_of(chain, 1, is_rough)
    if from then
        local words_from, pages_from, blank_from = self:rest_at(chain, from, is_rough)
        local words_to, pages_to, blank_to = self:rest_at(chain, to, is_rough)
        return { words = words_from, pages = pages_from, words_after = words_to, pages_after = pages_to,
            blank = blank_from, blank_after = blank_to, blank_share = blank_in_all / count,
            target_xp = chain.target_xp, is_book = chain.is_book, is_last_page = false, is_rough = is_rough }
    end
    -- Two pages may be in view, and are turned together.
    local step = self.is_rolling and self.doc:getVisiblePageNumberCount() or 1
    local after = math.min(i + step, count + 1)
    local words_after, blank_after = self:rest_of(chain, after, is_rough)
    return { words = words, pages = math.ceil((count - i + 1) / step),
        words_after = words_after, pages_after = math.ceil((count - after + 1) / step),
        blank = blank, blank_after = blank_after, blank_share = blank_in_all / count,
        target_xp = chain.target_xp, is_book = chain.is_book,
        is_last_page = not is_rough and self:is_last(page, chain, step), is_rough = is_rough }
end

return predictor
