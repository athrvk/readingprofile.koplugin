-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Counts a few pages spread over the story of a book that is new here, in moments of rest.

    s = sampler.new(ui, recorder)    one per open document
    s:start(), s:stop()
    s:turned()                       the reader turned a page: everything waits a moment
    s:is_working() -> bool
    s:sample() -> nil | table        for readingprofile_fit, once all pages are counted

One page in a slice, and only when the chapter in view is counted. The text of far pages is only
counted, never kept. Nothing is counted in a PDF, in a book that scrolls, or while KOReader lays the
book out in parts; and no more, until the book is opened again, where it takes long.
]]

local UIManager = require("ui/uimanager")
local time = require("ui/time")
local backmatter = require("readingprofile_backmatter")
local classify = require("readingprofile_classify")
local constants = require("readingprofile_constants")
local fit = require("readingprofile_fit")
local scroll = require("readingprofile_scroll")
local textstats = require("readingprofile_textstats")

local C = constants.defaults

-- Between two pages, and after a page turn. How often it waits for something on one page.
-- Each ten times it waits a second longer, as every look may wake a sleeping processor.
local BREAK_S, REST_S, MOST_WAITS = 0.1, 1, 60
-- The middle one of the first so many pages says whether counting takes long here.
local COST_PAGES = 5

local sampler = {}

local Sampler = {}
Sampler.__index = Sampler

function sampler.new(ui, recorder)
    local self = setmetatable({ ui = ui, doc = ui.document, recorder = recorder, costs = {} }, Sampler)
    self.on_slice = function()
        local ok, err = pcall(self.slice, self)
        if ok then return end
        self:stop()
        require("readingprofile_profile").report("the sample of the book", err)
    end
    return self
end

-- The pages to count: the middle of each of FIT_PAGES equal parts of the story.
function Sampler:plan(signature)
    local doc, toc = self.doc, self.ui.toc and self.ui.toc.toc
    local count = doc:getPageCount()
    local back = backmatter.page(toc)
    if not back or backmatter.share(back, count) >= 1 then back = nil end
    local first, last = fit.start(toc, count), (back or count + 1) - 1
    -- Pages outside the reading order aren't part of it.
    local pages = doc:getTotalPagesLeft(first) - (back and doc:getTotalPagesLeft(back) or -1)
    local plan = { signature = signature, todo = {}, sizes = {}, pages = pages,
        at_once = doc:getVisiblePageNumberCount(),
        text = { units = 0, sentences = 0, pages = 0, words = 0, uncommon = 0 } }
    local n, before = math.min(C.FIT_PAGES, last - first + 1), 0
    for i = 1, n do
        local page = first + math.floor((i - 0.5) * (last - first + 1) / n)
        -- Where the last page of a book ends can't be asked.
        if page > before and page < count and doc:getPageFlow(page) == 0 then
            plan.todo[#plan.todo + 1], before = page, page
        end
    end
    return plan
end

function Sampler:count(page, language)
    -- The method of the class, as in the predictor: the one of the document would throw away the
    -- drawn page.
    local text = require("document/credocument").getTextFromXPointers(self.doc, self.doc:getPageXPointer(page),
        self.doc:getPageXPointer(page + 1))
    local stats, sum = textstats.count(text or "", language), self.work.text
    local units = classify.units(stats) or 0
    table.insert(self.work.sizes, units)
    sum.units, sum.sentences, sum.pages = sum.units + units, sum.sentences + (stats.sentences or 0), sum.pages + 1
    if stats.uncommon_words then
        sum.words, sum.uncommon = sum.words + stats.words, sum.uncommon + stats.uncommon_words
    end
end

function Sampler:is_slow()
    if #self.costs < COST_PAGES then return false end
    local sorted = { unpack(self.costs) }
    table.sort(sorted)
    return sorted[math.ceil(#sorted / 2)] > C.COUNT_BUDGET_MS
end

function Sampler:is_in_parts()
    return self.doc.getPartialRerenderingsCount and self.doc:getPartialRerenderingsCount() > 0
        or (self.ui.rolling.nb_partial_rerenderings or 0) > 0
end

-- The time of the chapter in view comes first, but not those of the ones around it.
function Sampler:has_to_wait(now)
    local display = self.ui.readingprofile and self.ui.readingprofile.display
    if not display or not display.predictor or display:is_off() then return false end
    local predictor = display.predictor
    if predictor.signature ~= now.signature or predictor:is_too_slow() then return false end
    local chain = predictor:chain(now.page)
    return chain ~= nil and not chain.suffix
end

function Sampler:slice()
    if self.is_over then return end
    local now = self.recorder:now()
    if not self.ui.document or not now or self:is_in_parts() or scroll.is_on(self.ui) then return self:stop() end
    -- Goes on with the next page turn.
    if now.is_asleep then
        self.is_waiting = true
        return
    end
    local display = self.ui.readingprofile and self.ui.readingprofile.display
    if display and display.predictor and display.predictor.is_stopped then return self:stop() end
    if not now.model or not self.recorder.language_is_sure or self:has_to_wait(now) then
        self.waits = (self.waits or 0) + 1
        if self.waits <= MOST_WAITS then return self:later(REST_S * math.ceil(self.waits / 10)) end
        self.is_waiting = true
        return
    end
    if not self.recorder.language then return self:stop() end
    if require("readingprofile_recorder").load_common_words(self.recorder.language) then return self:later(BREAK_S) end
    if not self.work or self.work.signature ~= now.signature then self.work = self:plan(now.signature) end
    local page = table.remove(self.work.todo, 1)
    if page then
        local began = time.now()
        self:count(page, self.recorder.language)
        self.costs[#self.costs + 1] = time.to_ms(time.now() - began)
        if self:is_slow() then return self:stop() end
    end
    if self.work.todo[1] then return self:later(BREAK_S) end
    self.is_done = true
end

function Sampler:later(seconds)
    self.is_waiting = false
    UIManager:unschedule(self.on_slice)
    UIManager:scheduleIn(seconds, self.on_slice)
end

function Sampler:start()
    if self.is_over or self.is_done or not self.ui.rolling then return end
    self:later(REST_S)
end

function Sampler:turned()
    self.waits = 0
    -- Another look of the book has other pages.
    local now = self.is_done and self.recorder:now()
    if now and now.signature ~= self.work.signature then self.is_done = false end
    self:start()
end

function Sampler:stop()
    self.is_over = true
    UIManager:unschedule(self.on_slice)
end

function Sampler:is_working() return self.ui.rolling ~= nil and not self.is_over and not self.is_done and not self.is_waiting end

function Sampler:sample()
    return self.is_done and #self.work.sizes > 0 and self.work or nil
end

return sampler
