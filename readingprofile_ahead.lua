-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Reads the text ahead in the chapter and finds the next good place to stop: a break that is
printed there, or in an English book the end of a scene, as far as the net is sure.

    a = ahead.new(ui, predictor)         one per open document
    a:has_work(page, language, signature) -> bool    whether slice() would find something to do
    a:slice(page, language, signature) -> more       works for less than SLICE_MS
    a:stop(page, signature) -> nil | { page, share, id, version, weights_version }
                                         the next one from this page on: share of the page is
                                         above it. id: the same for the same place in a layout.
                                         weights_version: nil for a printed break

    a:forget()                           what was read of the text
    ahead.load_step, text_of, page_of, find_page, split    parts of it for readingprofile_scene

signature: of the layout. With another one everything is found anew. None of these raises.

Nothing of the text is written down. What was read stays in memory until another part is
read or the book is closed. It begins once the predictor has counted the chapter, and not at all in a book in which
that takes long. If anything goes wrong there are no such places in this book any more; the
time left goes on.
]]

local DataStorage = require("datastorage")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local time = require("ui/time")
local constants = require("readingprofile_constants")
local models = require("readingprofile_models")
local stops = require("readingprofile_stops")

local C = constants.defaults

local PLUGIN_DIR = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
-- Not where the files of the other models lie: those are tried on the history first.
local FOLDERS = { PLUGIN_DIR .. "/models/text", DataStorage:getDataDir() .. "/readingprofile/models/text" }
-- Read in one go at most, and from how many pages before the one in view: what is around a
-- place says whether it is one.
local MOST_PAGES, PAGES_BEFORE = 60, 4
-- When this few pages of it are left, the next part of a long chapter is read.
local FEW_LEFT = 12
-- How far ahead a place is looked for, in bytes: about 2,500 words, ten minutes for most.
local LOOK_AHEAD = 14000
-- One step that takes this long holds up the reader.
local STALL_MS = 500
-- Chapters with a printed break, before the book is one that prints them.
local CHAPTERS_WITH_BREAKS = 2

local ahead = {}

-- The net, once for all books -----------------------------------------------------------------

--[[
    todo    the files to look at; nil: not begun
    params  of the newest one that is right
    net     made from it, or false if there is none
]]
local shelf = {}

local function find_files()
    local files = {}
    for _i, folder in ipairs(FOLDERS) do
        if lfs.attributes(folder, "mode") == "directory" then
            for name in lfs.dir(folder) do
                if name:match("%.rpmodel$") and lfs.attributes(folder .. "/" .. name, "mode") == "file" then
                    files[#files + 1] = folder .. "/" .. name
                end
            end
        end
    end
    table.sort(files)
    return files
end

local function fits(params, language)
    if not params or params.model ~= stops.NAME or not stops.check(params) then return false end
    for _i, lang in ipairs(params.languages) do
        if lang == language then return true end
    end
    return false
end

-- A little of reading and checking the files. True while there is more to do.
local function load_step()
    if shelf.net ~= nil then return false end
    shelf.todo = shelf.todo or find_files()
    if shelf.reader then
        if shelf.reader:step() then
            local params = shelf.reader.params
            if fits(params, "en") and (not shelf.params or params.weights_version > shelf.params.weights_version) then
                shelf.params = params
            end
            shelf.reader = nil
        end
    elseif shelf.todo[1] then
        local path = table.remove(shelf.todo)
        local file = io.open(path, "rb")
        -- Its size in one go: no file stays open when the book is closed. Checking it is what takes time.
        local bytes = file and file:read(models.MAX_FILE + 1)
        if file then file:close() end
        local at = 0
        shelf.reader = bytes and models.reader(function(n)
            at = at + n
            return bytes:sub(at - n + 1, at)
        end, #bytes)
    else
        shelf.net = shelf.params and stops.new(shelf.params) or false
        shelf.version, shelf.params = shelf.params and shelf.params.weights_version, nil
        return false
    end
    return true
end

-- One book -------------------------------------------------------------------------------------

local Ahead = {}
Ahead.__index = Ahead

--[[
    part        what is read of a chapter: pages first .. last in a row
    coming      the next one, until its first places are known
        key, language     the chapter, and what the book is written in
        starts            [page] = where its text begins in all of the text, also of last + 1
        text              all of it, until the paragraphs are known
        from, to          [i] = where paragraph i begins and ends
        stretch           what readingprofile_stops makes of it
        done              all places before this paragraph are known
    broken      [chapter's key] = true: there is a printed break
    has_breaks  this book prints its breaks, so the net isn't asked
]]
function ahead.new(ui, predictor)
    return setmetatable({ ui = ui, doc = ui.document, predictor = predictor, broken = {} }, Ahead)
end

function Ahead:use_layout(signature)
    if self.signature ~= signature then
        self.signature = signature
        -- The predictor knows whether these pages were there before.
        local p = self.predictor
        self.memory = p.signature == signature and p.memory or {}
        self.memory.broken = self.memory.broken or {}
        self.part, self.coming, self.broken = self.memory.part, nil, self.memory.broken
        self.has_breaks = self.has_breaks or self.memory.has_breaks
    end
end

-- What is remembered for a layout stays, for when it is wanted again.
function Ahead:forget() self.part, self.coming, self.signature = nil, nil, nil end

local function short(language) return language and language:match("^%a+"):lower() or nil end

-- The chapter with this page, if its pages are counted. Not on the last page of a book:
-- nobody knows where its text ends, and there is nothing to stop before.
function Ahead:chain(page)
    local p = self.predictor
    if self.is_off or not self.ui.rolling or p.is_dear or page >= self.doc:getPageCount() then return nil end
    -- After its look was changed, KOReader lays out only the chapters it needs until it opens the
    -- book again by itself. Until then the pages move while they are read.
    if self.doc.getPartialRerenderingsCount and self.doc:getPartialRerenderingsCount() > 0 then return nil end
    local chain = p.chains[p:target(page) or "end"]
    return chain and chain.suffix and chain.index[page] and chain or nil
end

local function is_current(part, page, language, chain)
    if not part or part.key ~= chain.key or part.language ~= short(language) then return false end
    if page < part.first or page > part.last then return false end
    return part.is_to_the_end or part.last - page >= FEW_LEFT
end

-- The last paragraph that is near enough to be of interest.
local function limit_of(part, page)
    local from = part.starts[page] + LOOK_AHEAD
    local i = part.limit or 1
    if (part.from[i] or 0) > from then i = 1 end
    while part.from[i + 1] and part.from[i + 1] <= from do i = i + 1 end
    part.limit = i
    return i
end

function Ahead:needs_work(page, language)
    local chain = self:chain(page)
    if not chain then return false end
    local part = self.part
    if not is_current(part, page, language, chain) then return true end
    return not part.stretch or part.done < limit_of(part, page)
end

function Ahead:begin(page, language, chain)
    local first = page
    for _i = 1, PAGES_BEFORE do
        local before = self.doc:getPrevPage(first)
        if before ~= first - 1 or before < 1 or (self.predictor:target(before) or "end") ~= chain.key then break end
        first = before
    end
    local i, count = chain.index[page], #chain.pages
    local last = page
    while i < count and chain.pages[i + 1] == last + 1 and last - first + 1 < MOST_PAGES
            and last + 1 < self.doc:getPageCount() do
        i, last = i + 1, last + 1
    end
    self.coming = { key = chain.key, language = short(language), first = first, last = last, starts = {}, xps = {},
        is_to_the_end = i == count or chain.pages[i + 1] ~= last + 1 or last + 1 >= self.doc:getPageCount(),
        end_xp = i == count and chain.target_xp or nil, next_page = first, done = 0 }
end

local function text_of(doc, from, to)
    -- Not the document's own method, which would also throw away the drawn page.
    return require("document/credocument").getTextFromXPointers(doc, from, to) or ""
end

-- Where each page begins in the text. Page by page the text doesn't say whether a paragraph
-- goes on, so each page is found again in all of it.
function Ahead:find_page(part)
    local page, doc = part.next_page, self.doc
    if not part.text then
        part.xps[page] = doc:getPageXPointer(page)
        local end_xp = part.end_xp or doc:getPageXPointer(part.last + 1)
        part.text = text_of(doc, part.xps[page], end_xp)
        part.at = 1
        return
    end
    part.starts[page] = part.at
    if page > part.last then
        part.starts[page] = #part.text + 1
        part.next_page, part.xps = nil, nil
        return
    end
    part.next_page = page + 1
    if page == part.last then return end
    part.xps[page + 1] = doc:getPageXPointer(page + 1)
    local text = text_of(doc, part.xps[page], part.xps[page + 1])
    if part.text:sub(part.at, part.at + #text - 1) ~= text then error("the pages don't add up") end
    part.at = part.text:find("[^\n]", part.at + #text) or #part.text + 1
end

function Ahead:split(part)
    local texts, at = {}, 1
    part.from, part.to = {}, {}
    while at <= #part.text do
        local line_end = part.text:find("\n", at, true) or #part.text + 1
        if line_end > at then
            local i = #texts + 1
            texts[i], part.from[i], part.to[i] = part.text:sub(at, line_end - 1), at, line_end - 1
        end
        at = line_end + 1
    end
    part.text = nil
    part.stretch = (part.language == "en" and shelf.net or stops.new()):stretch(texts)
end

-- True while there is more to do.
function Ahead:step(page, language)
    local chain = self:chain(page)
    if not chain then return false end
    if language and short(language) == "en" and not self.has_breaks and load_step() then return true end
    local part = self.part
    if not is_current(part, page, language, chain) then
        part = self.coming
        if not is_current(part, page, language, chain) then
            self:begin(page, language, chain)
            return true
        end
    end
    if part.next_page then
        self:find_page(part)
    elseif not part.stretch then
        self:split(part)
    else
        local limit = limit_of(part, page)
        if part.stretch:step(limit, self.has_breaks) then
            return true
        end
        if next(part.stretch.breaks) and not self.broken[part.key] then
            self.broken[part.key] = true
            local count = 0
            for _key in pairs(self.broken) do count = count + 1 end
            self.has_breaks = count >= CHAPTERS_WITH_BREAKS
            self.memory.has_breaks = self.has_breaks
        end
        part.done = limit
        if part == self.coming then self.part, self.coming, self.memory.part = part, nil, part end
        return false
    end
    return true
end

function Ahead:work(page, language)
    local began = time.now()
    local before, dearest = began, 0
    while true do
        local work_s = os.clock()
        if not self:step(page, language) then return false end
        if (os.clock() - work_s) * 1000 > STALL_MS then error("too slow") end
        local now = time.now()
        dearest, before = math.max(dearest, time.to_ms(now - before)), now
        -- Another one like these has to fit.
        if time.to_ms(now - began) + dearest > C.SLICE_MS then return true end
    end
end

local function page_of(part, at)
    local page = part.first
    while page < part.last and part.starts[page + 1] <= at do page = page + 1 end
    return page
end

function Ahead:find_stop(page)
    local part, chain = self.part, self:chain(page)
    if not chain or not part or part.key ~= chain.key or not part.stretch or page < part.first or page > part.last then
        return nil
    end
    local from, stretch = part.starts[page], part.stretch
    local sure = not self.has_breaks and stretch.model.sure or math.huge
    for i = 2, math.min(part.done, limit_of(part, page)) do
        local at = part.to[stretch.breaks[i] or i - 1]
        if at >= from and (stretch.breaks[i] or (stretch.scores[i] or -math.huge) >= sure) then
            local on = page_of(part, at)
            return { page = on, share = (at - part.starts[on] + 1) / math.max(1, part.starts[on + 1] - part.starts[on]),
                id = part.key .. " " .. on .. " " .. at - part.starts[on], version = stops.VERSION,
                weights_version = not stretch.breaks[i] and shelf.version or nil }
        end
    end
    return nil
end

-- After an error there are none in this book. The log gets a place in the code, no text of the book.
local function guarded(name)
    return function(self, page, language, signature)
        if self.is_off then return nil end
        local ok, result = pcall(function()
            self:use_layout(signature)
            return self[name](self, page, language)
        end)
        if ok then return result end
        logger.info("ReadingProfile: no places to stop in this book", tostring(result):match("[%w_]+%.lua:%d+") or "")
        self.is_off = true
        if self.memory then self.memory.part = nil end
        self:forget()
        return nil
    end
end

Ahead.has_work = guarded("needs_work")
Ahead.slice = guarded("work")
-- For readingprofile_scene, which looks the other way. Of the self that is given only `doc` is asked.
ahead.load_step, ahead.text_of, ahead.page_of = load_step, text_of, page_of
ahead.find_page, ahead.split = Ahead.find_page, Ahead.split

local find = guarded("find_stop")
function Ahead:stop(page, signature) return find(self, page, nil, signature) end

return ahead
