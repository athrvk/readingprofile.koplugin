-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Does a new model file do as well as what is used now, and as what everyone
starts with? They all read this
reader's saved history from its start, side by side, and are asked the same
questions on the way. Pure: no KOReader imports, no clock.

    t = trial.new(old, new, C, base) two contestants that know nothing yet, or three: base is the
                                     shipped file or the built-in values, if old is neither
    t:add("book", row)               all books first
    t:add("page_view", row)          then the page views, by id, as many at a time as fit a slice
    t:result() -> { verdict, questions, sittings, old, new, base }
                                     verdict: "good_enough", "worse", or "undecided" (too little
                                     to tell); old, new, base: the average losses
    trial.contestant(module, params, C)      for a model with the shape of the speed model

A contestant is anything with these four, such as the panel with other files:

    c:set_language(book_id, lang)    c:learn(row)    c:learning(book_id) -> boolean
    c:predict(book_id, words, pages) -> { mid_s, low_s, high_s }

When the trial is over, the new one has learned the whole history. If it won, its
state is the personal layer for the new weights, and nothing is learned twice.

THE QUESTION. When a page appears: how long until a place that is about 5, or
about 20, minutes further on? One of each is open at a time, so that the answers
don't tell the same story over and over. It counts if the reader got there in the
same sitting, reading all the text in between. This is a short form of what
tools/replay.lua asks, for one pass over the rows with little memory.

THE LOSS. For the estimate and its range together: the weighted interval score
of Bracher et al. (2021) with one range of 80%. A range that is too narrow costs
as much as one that is too wide, and nobody wins by guessing low. In shares of
the length asked for, so 5 and 20 minutes count alike.

THE VERDICT. One reader's history can't tell files apart that differ by 1 or 2%: that is
chance. So the new one is taken unless it is clearly worse, and nobody may call it better.
Its weights come from more readers than this one, which is why it gets the benefit.
But 2% on top of 2% on top of 2% is no chance any more. So the same holds against `base`,
which stays the same while one file follows another.
]]

local classify = require("readingprofile_classify")
local constants = require("readingprofile_constants")

local trial = { VERSION = "trial-3" }

local Trial = {}
Trial.__index = Trial

local HORIZONS_S = { 300, 1200 }
-- Fewer than this say more about chance than about the models.
local MIN_QUESTIONS, MIN_SITTINGS = 40, 10
-- What is less than this is chance.
local NOISE = 1.02
-- A word cut at a page break may count on both pages.
local SLACK_UNITS = 2
-- The share of outcomes that a range should miss.
local MISSES = 0.2

local function finite(value)
    return type(value) == "number" and value - value == 0 and value or nil
end

-- Contestants -----------------------------------------------------------------------

local Contestant = {}
Contestant.__index = Contestant

function trial.contestant(module, params, C)
    return setmetatable({ model = (module.new(nil, params, C)), C = C or constants.defaults }, Contestant)
end

function Contestant:set_language(book_id, lang) self.model:set_language(book_id, lang) end
function Contestant:learning(book_id) return self.model:learning(book_id) end
function Contestant:predict(...) return self.model:predict(...) end

-- As the recorder does it.
function Contestant:learn(row)
    local units = classify.units(row)
    local expected = units and units > 0 and self.model:expected_page_s(row.book_id, units) or nil
    local obs = classify.observation(row, expected, self.C, self.model:learning(row.book_id))
    if obs then self.model:update(obs) end
end

-- The trial ---------------------------------------------------------------------------

--[[
    books      [id] = { lang, total, units, pages }: units and pages counted so far
    paces      [lang] = { s, units }: only for how far ahead to ask. No model has a part in it
    open       [horizon] = { book_id, target, ends, answers, asked_ts, front, ts, start }
               front: read up to here without a hole. ts, start: the last page before the target
    ends_ts    when the last page view was over; nil before the first
]]
function trial.new(old, new, C, base)
    return setmetatable({ old = old, new = new, base = base, C = C or constants.defaults, books = {}, paces = {}, open = {},
        questions = 0, sittings = 0, sitting = 0, scored_in = nil, loss_old = 0, loss_new = 0, loss_base = 0 }, Trial)
end

-- Whatever the new one does wrong is its own fault, and ends the trial.
function Trial:ask_new(method, ...)
    if self.has_failed then return nil end
    local ok, answer = pcall(self.new[method], self.new, ...)
    if not ok then self.has_failed = true end
    return ok and answer or nil
end

-- If the base raises there is nothing to compare with, and that isn't the new one's fault.
function Trial:ask_base(method, ...)
    if not self.base then return nil end
    local ok, answer = pcall(self.base[method], self.base, ...)
    if not ok then self.base = nil end
    return ok and answer or nil
end

function Trial:book(row)
    if row.id == nil then return end
    local lang = type(row.text_language) == "string" and row.text_language or nil
    -- It may come again, when its language has been found.
    local known = self.books[row.id] or { units = 0, pages = 0 }
    self.books[row.id] = known
    known.lang, known.total = lang or "", finite(row.total_words)
    self.old:set_language(row.id, lang)
    self:ask_new("set_language", row.id, lang)
    self:ask_base("set_language", row.id, lang)
end

-- No estimate is one of 0 s: as wrong as the time was long.
local function loss(answer, real_s, horizon_s)
    answer = type(answer) == "table" and answer or {}
    local mid = finite(answer.mid_s) or 0
    local low, high = finite(answer.low_s) or mid, finite(answer.high_s) or mid
    local outside = math.max(0, low - real_s, real_s - high)
    local range = MISSES / 2 * math.max(0, high - low) + outside
    return (math.abs(real_s - mid) / 2 + range) / 1.5 / horizon_s
end

-- The page that has just appeared may be the end of an open question, or spoil it.
function Trial:follow(q, horizon_s, row, start, finish, is_flip)
    if not start or start > q.front + SLACK_UNITS then return nil end -- text was skipped
    if start >= q.target then
        -- The place is inside the page before, mostly.
        local share = (q.target - q.start) / (start - q.start)
        local real_s = q.ts + (row.start_ts - q.ts) * share - q.asked_ts
        if real_s > 0 then
            self.loss_old = self.loss_old + loss(q.old, real_s, horizon_s)
            self.loss_new = self.loss_new + loss(q.new, real_s, horizon_s)
            self.loss_base = self.loss_base + loss(q.base, real_s, horizon_s)
            self.questions = self.questions + 1
            if self.scored_in ~= self.sitting then
                self.scored_in, self.sittings = self.sitting, self.sittings + 1
            end
        end
        return nil
    end
    q.ts, q.start = row.start_ts, start
    if not is_flip then q.front = math.max(q.front, finish) end
    return q
end

function Trial:ask(horizon_s, row, book, pace, start, finish)
    local words = math.max(1, math.floor(horizon_s / pace + 0.5))
    if book.total and start + words > book.total then return nil end
    if self.old:learning(row.book_id) or self:ask_new("learning", row.book_id)
        or self:ask_base("learning", row.book_id) then return nil end
    local per_page = (book.units + finish - start) / (book.pages + 1)
    local pages = math.max(1, math.floor(words / per_page + 0.5))
    return { book_id = row.book_id, target = start + words, asked_ts = row.start_ts, front = finish,
        ts = row.start_ts, start = start, old = self.old:predict(row.book_id, words, pages),
        new = self:ask_new("predict", row.book_id, words, pages),
        base = self:ask_base("predict", row.book_id, words, pages) }
end

function Trial:page_view(row)
    if row.book_id == nil then return end
    local gap_s = self.C.SITTING_GAP_S
    local start_ts = finite(row.start_ts)
    -- Times are only compared within a sitting. A gap too short for a new one but not
    -- explained by the page views may be a clock that was set, so it ends the questions too.
    local away_s = start_ts and self.ends_ts and start_ts - self.ends_ts
    if not away_s or away_s > gap_s then self.sitting = self.sitting + 1 end
    if not away_s or math.abs(away_s) > self.C.CLOCK_JUMP_S then self.open = {} end

    local book = self.books[row.book_id] or { lang = "", units = 0, pages = 0 }
    self.books[row.book_id] = book
    local units = row.counted == 1 and classify.units(row) or nil
    local start = finite(row.word_offset)
    local page_s = math.max(0, (finite(row.awake_s) or 0) - (finite(row.covered_s) or 0))
    local is_flip = not units or page_s < classify.fastest_s(row, self.C)
    local finish = start and start + (units or 0)
    local pace = self.paces[book.lang] or { s = 60 * self.C.LEARNING_WORDS / self.C.FIRST_SPEED_WPM,
        units = self.C.LEARNING_WORDS }
    self.paces[book.lang] = pace

    for i, horizon_s in ipairs(HORIZONS_S) do
        local q = self.open[i]
        if q and q.book_id == row.book_id then
            self.open[i] = self:follow(q, horizon_s, row, start, finish, is_flip)
        end
        if not self.open[i] and start_ts and start and units and units > 0 and not is_flip then
            self.open[i] = self:ask(horizon_s, row, book, pace.s / pace.units, start, finish)
        end
    end

    self.old:learn(row)
    self:ask_new("learn", row)
    self:ask_base("learn", row)
    if units and units > 0 and not is_flip and page_s <= self.C.PAUSE_CAP_MAX_S then
        pace.s, pace.units = pace.s + page_s, pace.units + units
        book.units, book.pages = book.units + units, book.pages + 1
    end
    self.ends_ts = start_ts and start_ts + (finite(row.total_s) or 0)
    if (finite(row.longest_sleep_s) or 0) > gap_s or (finite(row.covered_s) or 0) > gap_s then
        self.open, self.ends_ts = {}, nil
    end
end

function Trial:add(table_name, row)
    if type(row) ~= "table" then return end
    if table_name == "book" then self:book(row) elseif table_name == "page_view" then self:page_view(row) end
end

function Trial:result()
    local n = math.max(1, self.questions)
    local result = { questions = self.questions, sittings = self.sittings, old = self.loss_old / n,
        new = self.loss_new / n, base = self.base and self.loss_base / n or nil }
    if self.has_failed then
        result.verdict = "worse"
    elseif self.questions < MIN_QUESTIONS or self.sittings < MIN_SITTINGS then
        result.verdict = "undecided"
    else
        local bar = math.min(result.old, result.base or math.huge)
        result.verdict = result.new <= NOISE * bar and "good_enough" or "worse"
    end
    return result
end

return trial
