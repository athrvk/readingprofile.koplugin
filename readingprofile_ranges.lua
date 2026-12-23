-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Makes "80 % sure" true for this reader. The speed model says from when to when a time
ends; this widens or narrows that, separately for about 5, 15, 30 and 60 minutes ahead
and for the two ends, by how often the truth lay beyond them.
Pure: no KOReader imports, no clock.

    m, discarded = ranges.new(state, params, C)
    m:fit(mid_s, low_s, high_s) -> low_s, high_s
    m:update(horizon_s, low_s, mid_s, high_s, real_s)     the range as it was before fit()
    m:learn(row, units, pace, answer) -> settled          one finished page view, by id: see below
    m:state() -> table                                    with the open questions
    ranges.check(params) -> nil, err                      there is nothing to set

How it learns. Each end has a factor, as a logarithm. The truth should lie beyond an end
once in ten times. Each time it does, that end moves out by 9 steps; each time it doesn't,
in by 1. The two are even at exactly one in ten, whatever the errors look like ("online
conformal prediction"). First steps are larger. Neighbouring lengths learn half as
much from each other's truths, because an hour is rarely read to its end.

Questions. Truths come from questions the model asks itself while someone reads, and
never shows: when will N units more be read? Only one of each length at a time, as those
that overlap have nearly the same answer. They are forgotten when the sitting ends.

    m:learn(row, units, pace, answer)            asks what is to be asked as the page appears,
        and then lets it pass. Knows by itself when a new sitting or another book begins, so
        live and from the file it does the same. Nothing may have learned from the page yet.
        pace() -> pace_s; answer(units, turns), else as below
    m:forget()                                   no answer will come: a page is missing

    m:ask(book_id, pace_s, answer)               a page appeared
        pace_s = seconds a unit, about; answer(units) -> { mid_s, low_s, high_s, ... }
    m:passed(row, units, has_ended) -> { { horizon_s, answer, real_s } ... }
        a page is over: its page_view row, any kind; the units read on it, nil if it wasn't
        read; whether the sitting ended on it. Learns from the questions now settled and
        returns them, for the referee and the quantile model

Time spent on the way counts, whatever it went to: a menu, a look back, a page read again.
Text that was skipped is no reading, so a question is dropped when that happens.
]]

local classify = require("readingprofile_classify")
local constants = require("readingprofile_constants")

local ranges = { NAME = "ranges", VERSION = "ranges-1" }

local Model = {}
Model.__index = Model

local HORIZONS = { 300, 900, 1800, 3600 }
-- The truth may lie beyond each end this often.
local BEYOND = 0.1
-- The step: starts at the first, and falls to the second over about so many truths.
local FIRST_STEP, LAST_STEP, STEP_TRUTHS = 0.2, 0.05, 20
local NEIGHBOUR = 0.5
-- Longer times end later than the speed model thinks: seen on the made-up readers.
local FIRST_HIGH = { 0, 0.1, 0.1, 0.1 }
-- No factor is beyond exp(1.5), 4.5 times as wide.
local MOST = 1.5
local MOST_COUNT = 2 ^ 53
-- What a state holds of the reading going on, and its limits. All of it may be missing.
local GOING_ON = { front = { 0, 2 }, ends_ts = { 0, 1e11 }, units = { 0, 1e9 }, pages = { 0, 1e9 } }

local function within(value, low, high)
    return type(value) == "number" and value >= low and value <= high
end

-- A time that can be calculated with.
local function is_time(value)
    return within(value, 1e-3, 1e9)
end

local function is_range(low_s, mid_s, high_s)
    return is_time(low_s) and is_time(mid_s) and is_time(high_s) and low_s <= mid_s and mid_s <= high_s
end

function ranges.check()
    return nil, "this model has no params"
end

-- The three lists of a state, or nil if one is broken.
local function checked_copy(state)
    if type(state) ~= "table" or state.model_version ~= ranges.VERSION then return nil end
    local copy = {}
    for name, limits in pairs({ low = { -MOST, MOST }, high = { -MOST, MOST }, count = { 0, MOST_COUNT } }) do
        if type(state[name]) ~= "table" then return nil end
        copy[name] = {}
        for i = 1, #HORIZONS do
            if not within(state[name][i], limits[1], limits[2]) then return nil end
            copy[name][i] = state[name][i]
        end
    end
    return copy
end

-- The questions that were open, and how far the reading had come. Broken: nobody asked.
local function reading_of(state)
    local open, reading = {}, {}
    if type(state) ~= "table" or type(state.open) ~= "table" or state.book_id == nil then return open, reading end
    for i = 1, #HORIZONS do
        local q = state.open[tostring(i)]
        if q ~= nil then
            if type(q) ~= "table" or not is_range(q.low_s, q.mid_s, q.high_s)
                or not within(q.units, 0, 1e9) or not within(q.passed_s, 0, 1e9) then return {}, {} end
            open[i] = { book_id = state.book_id, units = q.units, passed_s = q.passed_s,
                answer = { low_s = q.low_s, mid_s = q.mid_s, high_s = q.high_s } }
        end
    end
    for name, limits in pairs(GOING_ON) do
        if state[name] ~= nil and not within(state[name], limits[1], limits[2]) then return {}, {} end
        reading[name] = state[name]
    end
    reading.book_id = state.book_id
    return open, reading
end

function ranges.new(state, _, C)
    local kept = checked_copy(state)
    local s = kept or { low = {}, high = {}, count = {} }
    if not kept then
        for i = 1, #HORIZONS do s.low[i], s.high[i], s.count[i] = 0, FIRST_HIGH[i], 0 end
    end
    local m = setmetatable({ s = s, gap_s = (C or constants.defaults).SITTING_GAP_S }, Model)
    local reading
    m.open, reading = reading_of(kept and state)
    for name, value in pairs(reading) do m[name] = value end
    return m, state ~= nil and not kept
end

function Model:state()
    local copy = { model_version = ranges.VERSION }
    for name, list in pairs(self.s) do
        copy[name] = {}
        for i, value in ipairs(list) do copy[name][i] = value end
    end
    copy.open, copy.book_id = {}, self.book_id
    for i, q in pairs(self.open) do
        copy.open[tostring(i)] = { units = q.units, passed_s = q.passed_s, low_s = q.answer.low_s,
            mid_s = q.answer.mid_s, high_s = q.answer.high_s }
    end
    for name in pairs(GOING_ON) do copy[name] = self[name] end
    return copy
end

-- The two lengths a time lies between, and how near it is to the second, 0 to 1.
local function place(seconds)
    if seconds <= HORIZONS[1] then return 1, 1, 0 end
    for i = 2, #HORIZONS do
        if seconds <= HORIZONS[i] then
            return i - 1, i, math.log(seconds / HORIZONS[i - 1]) / math.log(HORIZONS[i] / HORIZONS[i - 1])
        end
    end
    return #HORIZONS, #HORIZONS, 0
end

function Model:fit(mid_s, low_s, high_s)
    if not is_range(low_s, mid_s, high_s) then return low_s, high_s end
    local i, j, near = place(mid_s)
    local low, high = self.s.low, self.s.high
    return mid_s * (low_s / mid_s) ^ math.exp(low[i] + near * (low[j] - low[i])),
        mid_s * (high_s / mid_s) ^ math.exp(high[i] + near * (high[j] - high[i]))
end

local function moved(value, step, is_beyond)
    return math.max(-MOST, math.min(MOST, value + step * ((is_beyond and 1 or 0) - BEYOND)))
end

function Model:update(horizon_s, low_s, mid_s, high_s, real_s)
    if not is_time(horizon_s) or not is_range(low_s, mid_s, high_s) or not is_time(real_s) then return end
    local s = self.s
    local low, high = self:fit(mid_s, low_s, high_s)
    local i, j, near = place(horizon_s)
    for k = 1, #HORIZONS do
        local own = math.max(k == i and 1 - near or 0, k == j and near or 0)
        local share = math.max(own, NEIGHBOUR ^ math.max(1, math.min(math.abs(k - i), math.abs(k - j))))
        s.count[k] = math.min(MOST_COUNT, s.count[k] + share)
        local step = share * math.max(LAST_STEP, FIRST_STEP / (1 + s.count[k] / STEP_TRUTHS))
        s.low[k] = moved(s.low[k], step, real_s < low)
        s.high[k] = moved(s.high[k], step, real_s > high)
    end
end

-- Questions --------------------------------------------------------------------------

function Model:ask(book_id, pace_s, answer)
    if not within(pace_s, 1e-3, 1e3) then return end
    for i, horizon_s in ipairs(HORIZONS) do
        if not self.open[i] then
            local units = math.max(1, math.floor(horizon_s / pace_s + 0.5))
            local a = answer(units)
            if type(a) == "table" and is_range(a.low_s, a.mid_s, a.high_s) then
                self.open[i] = { book_id = book_id, answer = a, units = units, passed_s = 0 }
            end
        end
    end
end

function Model:forget()
    self.open, self.front, self.book_id, self.ends_ts, self.units, self.pages = {}, nil, nil, nil, nil, nil
end

-- The units on this page that are new, or nil if text was skipped before or on it.
-- `front` is how far the book was read in this sitting, from 0 to 1.
function Model:new_units(row, units)
    local at, page = row.progress, within(row.page_count, 1, 1e7) and 1 / row.page_count
    if not within(at, 0, 1) or not page then return units or 0 end
    local front = self.front or at
    self.front = front
    -- Two pages may be in view, hence the 2.
    if at > front + 2.5 * page then return nil end
    -- Behind the front it has been read before, or it was only passed on the way back.
    if at < front - page / 2 then return 0 end
    if units then
        self.front = math.max(front, at + page)
    elseif row.left_by == "forward" and (classify.units(row) or 0) > 0 then
        return nil
    end
    return units or 0
end

function Model:passed(row, units, has_ended)
    local settled, wall_s = {}, type(row) == "table" and row.total_s
    if units ~= nil and not within(units, 0, 1e9) then units = nil end
    -- Nobody knows how long it took, or there won't be an answer.
    if has_ended or not within(wall_s, 0, 1e9) then
        self:forget()
        return settled
    end
    if self.book_id ~= row.book_id then
        if self.book_id ~= nil then self:forget() end
        self.book_id = row.book_id
    end
    units = self:new_units(row, units)
    if not units then
        self:forget()
        return settled
    end
    for i, horizon_s in ipairs(HORIZONS) do
        local question = self.open[i]
        if question and question.book_id ~= row.book_id then
            self.open[i] = nil
        elseif question and units < question.units then
            question.units, question.passed_s = question.units - units, question.passed_s + wall_s
        elseif question then
            -- The place lies somewhere on this page: its time is split by units.
            local real_s, a = question.passed_s + wall_s * question.units / units, question.answer
            self.open[i] = nil
            self:update(horizon_s, a.low_s, a.mid_s, a.high_s, real_s)
            settled[#settled + 1] = { horizon_s = horizon_s, answer = a, real_s = real_s }
        end
    end
    return settled
end

function Model:learn(row, units, pace, answer)
    local start_ts = within(row.start_ts, 0, 1e11) and row.start_ts or nil
    if self.book_id ~= row.book_id or start_ts and self.ends_ts and start_ts - self.ends_ts > self.gap_s then
        self:forget()
    end
    local in_view = classify.units(row) or 0
    local at, front = row.progress, self.front
    -- Not on a page that is looked at again: how long will that take?
    if in_view > 0 and not (within(at, 0, 1) and front and within(row.page_count, 1, 1e7)
        and at < front - 0.5 / row.page_count) then
        local per_page = ((self.units or 0) + in_view) / ((self.pages or 0) + 1)
        self:ask(row.book_id, pace(), function(n) return answer(n, n / per_page) end)
    end
    local settled = self:passed(row, units,
        (row.longest_sleep_s or 0) > self.gap_s or (row.covered_s or 0) > self.gap_s)
    -- Nil if the sitting ended here, or text was skipped: then all begins anew.
    if self.book_id ~= nil then
        self.ends_ts = start_ts and start_ts + row.total_s
        if in_view > 0 then self.units, self.pages = (self.units or 0) + in_view, (self.pages or 0) + 1 end
    end
    return settled
end

return ranges
