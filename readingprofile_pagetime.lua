-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
How long pages without text take in one book: scans and comics. Nobody knows what is on
such a page, so each is taken to last as long as this book's last ones did. Words a minute
play no part, neither the reader's nor a language's.
Pure: no KOReader imports, no clock.

    m, discarded = pagetime.new(state, params, C)
    m:learn(row) -> is_known          a finished page view, any kind; true: a page without text
    m:predict(book_id, pages) -> { mid_s, low_s, high_s }, learning
    m:state() -> table                JSON-safe

In scroll mode a row is about a part of a page, or about more than one. Such parts are put
together until they make a page, so that every page counts once, however small the steps.

An odd page, left open or skimmed, counts as at most a few times longer or shorter than
the usual one. Pages turned at once, like a cover or a blank leaf, don't count at all:
else a time would be learned from them before the book begins.
]]

local classify = require("readingprofile_classify")
local constants = require("readingprofile_constants")

local pagetime = { NAME = "pagetime", VERSION = "pagetime-1" }

local Model = { VERSION = pagetime.VERSION }
Model.__index = Model

-- The last pages of a book that are remembered, and how many it takes to say a time.
local MOST_PAGES, ENOUGH_PAGES = 20, 5
-- A large page of a dictionary takes eight minutes; nobody reads one for longer than the last.
local SHORTEST_S, LONGEST_S = 3, 900
-- So many times shorter or longer than the usual page. A pause is the likelier mistake.
local ODD_SHORT, ODD_LONG = 3, 2.5
-- Before the first page. Never shown: the line says that it is learning.
local FIRST_S = 60
-- How far the pages ahead may differ from those seen, as a share. Tuned on scanned books.
local BOOK_SD = 0.1
-- 80 % of a normal distribution lie within so many deviations.
local RANGE_SDS = 1.28

function pagetime.new(state, _params, C)
    -- parts: { share, seconds } of the page that isn't complete. Not saved: at most one page.
    local self = setmetatable({ C = C or constants.defaults, books = {}, parts = {} }, Model)
    if type(state) ~= "table" or type(state.books) ~= "table"
        or state.model_version and state.model_version ~= pagetime.VERSION then return self, true end
    for book_id, pages in pairs(state.books) do
        local kept = {}
        for i = 1, type(pages) == "table" and MOST_PAGES or 0 do
            local s = tonumber(pages[i])
            if s and s >= SHORTEST_S and s <= LONGEST_S then kept[#kept + 1] = s end
        end
        self.books[book_id] = kept
    end
    return self
end

function Model:state() return { model_version = pagetime.VERSION, books = self.books } end

function Model:learn(row)
    -- Only a page of an e-book has a position in the text. A picture in a novel is no scan.
    if row.start_xp or classify.page(row, nil, self.C).kind ~= "nontext" then return false end
    local share = tonumber(row.page_share) or 1
    if share <= 0 then return true end
    -- For a whole page like the part that was new.
    local page_s = (row.awake_s - (row.covered_s or 0)) / share
    -- Asleep in the middle of it: nobody knows how much of the time went to reading.
    if page_s < SHORTEST_S or (row.idle_before_sleep_s or 0) > self.C.UNCERTAIN_MIN_S then return true end
    local key = tostring(row.book_id)
    local pages = self.books[key] or {}
    self.books[key] = pages
    page_s = math.min(page_s, LONGEST_S)
    local part = self.parts[key] or { 0, 0 }
    part = { part[1] + share, part[2] + share * page_s }
    -- Almost a page is one: two halves needn't add up exactly.
    local whole = math.floor(part[1] + 0.05)
    if whole >= 1 then
        page_s = part[2] / part[1]
        for _ = 1, math.min(whole, MOST_PAGES) do
            pages[#pages + 1] = math.floor(page_s * 10 + 0.5) / 10
            if #pages > MOST_PAGES then table.remove(pages, 1) end
        end
        local rest = math.max(0, part[1] - whole)
        part = { rest, rest * page_s }
    end
    self.parts[key] = part
    return true
end

function Model:predict(book_id, pages)
    local seen = self.books[tostring(book_id)] or {}
    local count = #seen
    if pages <= 0 then return { mid_s = 0, low_s = 0, high_s = 0 }, false end
    local learning = count < ENOUGH_PAGES
    if count == 0 then seen, count = { FIRST_S }, 1 end
    local sorted = {}
    for i, s in ipairs(seen) do sorted[i] = s end
    table.sort(sorted)
    local usual = (sorted[math.floor((count + 1) / 2)] + sorted[math.ceil((count + 1) / 2)]) / 2
    local sum, squares = 0, 0
    for _, s in ipairs(seen) do
        s = math.max(usual / ODD_SHORT, math.min(usual * ODD_LONG, s))
        sum, squares = sum + s, squares + s * s
    end
    local mean = sum / count
    local variance = math.max(0, squares / count / mean ^ 2 - 1) * count / math.max(1, count - 1)
    -- What isn't known about the mean, about these pages ahead, and about the book.
    local off = math.exp(RANGE_SDS * math.sqrt(variance / count + variance / math.max(1, pages) + BOOK_SD ^ 2))
    local mid_s = mean * pages
    return { mid_s = mid_s, low_s = mid_s / off, high_s = mid_s * off }, learning
end

return pagetime
