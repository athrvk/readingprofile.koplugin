-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
What KOReader's own reading statistics would say. For the made-up readers: the
replay compares our estimates with KOReader's, "average time per page x pages
left". Follows plugins/statistics.koplugin/main.lua and readertoc.lua of KOReader
v2026.07; tests/plugin/koreader_statistics.lua runs both side by side.

    s = statistics.new()                 one per book, for its whole history
    s:open(ts, boot, page, page_count)   ts: wall clock; boot: seconds since the start
    s:arrive(ts, boot, page)             another page, or the same one further down
    s:rerendered(ts, page_count)         after arrive(), if the layout changed
    s:settle(ts)                         after the page was drawn
    s:suspend(ts), s:resume(ts, boot), s:close(ts)
    s.avg_s                              seconds per page as KOReader has it, or nil
    statistics.pages_left(ticks, page, page_count) -> left, is_start, next_tick
        ticks: the pages on which chapters start. next_tick: nil in the last chapter

What KOReader does, and what shows in the numbers:

- A page counts with 5 to 120 seconds; less is nothing, more is 120.
- With two pages side by side all the time goes to the left one, but the pages
  left are counted singly. So the time left comes out about twice too long.
- While scrolling, a page lasts until the top of the screen is on another one.
- After a change of the layout the old pages are spread over the new numbers.
]]

local statistics = {}

local MIN_S, MAX_S = 5, 120
local TURNS_BEFORE_FLUSH = 50
local AUTO_SAVE_S = 15 * 60

local floor, max, min = math.floor, math.max, math.min

local Statistics = {}
Statistics.__index = Statistics

function statistics.new()
    -- rows: the database, { page, seconds, page count at that time } one after
    -- the other. sums: seconds by page in the present page count.
    return setmetatable({ rows = {}, known = {}, sums = {}, pages = 0, read_pages = 0, read_s = 0 }, Statistics)
end

-- SQLite divides whole numbers towards zero.
local function divide(a, b)
    return a < 0 and -floor(-a / b) or floor(a / b)
end

-- One row of the database, spread over the pages of the present layout.
function Statistics:count(page, seconds, total)
    local first = divide((page - 1) * self.pages, total) + 1
    local last = max(first, divide(page * self.pages, total))
    seconds = divide(seconds, last - first + 1)
    for p = first, last do
        local before = self.sums[p]
        if not before then self.read_pages = self.read_pages + 1 end
        self.sums[p] = (before or 0) + seconds
        self.read_s = self.read_s + min(self.sums[p], MAX_S) - min(before or 0, MAX_S)
    end
end

function Statistics:set_pages(count)
    if count == self.pages then return end
    self.pages, self.sums, self.read_pages, self.read_s = count, {}, 0, 0
    for i = 1, #self.rows, 3 do self:count(self.rows[i], self.rows[i + 1], self.rows[i + 2]) end
end

-- Forgets what waits in memory. The page in front keeps the moment it appeared.
function Statistics:reset(since)
    self.turns, self.new_pages, self.new_s = 0, 0, 0
    self.visits = {}
    if since then self.visits[self.page] = { { since, 0 } } end
end

-- insertDB
function Statistics:save(ts, new_count)
    local visits = self.visits[self.page]
    local last = visits and visits[#visits]
    local since = last and last[2] == 0 and last[1] or ts
    for page, list in pairs(self.visits) do
        for _, visit in ipairs(list) do
            local key = page * 2 ^ 32 + visit[1]
            if visit[2] > 0 and not self.known[key] then
                self.known[key] = true
                local n = #self.rows
                self.rows[n + 1], self.rows[n + 2], self.rows[n + 3] = page, visit[2], self.count_now
                self:count(page, visit[2], self.count_now)
            end
        end
    end
    self:set_pages(new_count or self.count_now)
    self.avg_s = self.read_pages > 0 and self.read_s / self.read_pages or nil
    self:reset(since)
end

function Statistics:open(ts, boot, page, page_count)
    self.count_now, self.saved_at, self.save_due = page_count, boot, false
    if #self.rows == 0 then self.pages = page_count end
    self.page = 0 -- no page yet
    self:reset()
    self.avg_s = self.read_pages > 0 and self.read_s / self.read_pages or MAX_S / 2
    self:arrive(ts, boot, page)
end

-- Files the time on the page in front. True if it was known since when.
function Statistics:leave(ts)
    self.turns = self.turns + 1
    local visits = self.visits[self.page]
    local visit = visits and visits[#visits]
    if not visit then return false end
    local seconds = min(ts - visit[1], MAX_S)
    if seconds >= MIN_S then
        self.new_s = self.new_s + seconds
        if #visits == 1 and visit[2] == 0 then self.new_pages = self.new_pages + 1 end
        visit[2] = visit[2] + seconds
    end
    return true
end

function Statistics:arrive(ts, boot, page)
    ts = floor(ts)
    if boot - self.saved_at >= AUTO_SAVE_S then self.saved_at, self.save_due = boot, true end
    if page == self.page then return end
    if self:leave(ts) then
        if self.turns >= TURNS_BEFORE_FLUSH then self.turns, self.save_due = 0, true end
        local pages = self.read_pages + self.new_pages
        if pages > 0 then self.avg_s = (self.read_s + self.new_s) / pages end
        self.visits[page] = self.visits[page] or {}
        table.insert(self.visits[page], { ts, 0 })
    else
        self.visits[page] = { { ts, 0 } }
    end
    self.page = page
end

function Statistics:rerendered(ts, page_count)
    if page_count ~= self.count_now then self:save(floor(ts), page_count) end
    self.count_now = page_count
end

function Statistics:settle(ts)
    if not self.save_due then return end
    self.save_due = false
    self:save(floor(ts))
end

function Statistics:suspend(ts)
    self:save(floor(ts))
    self.paused_at = floor(ts)
end

function Statistics:resume(ts, boot)
    local visits = self.visits[self.page]
    if self.paused_at and visits then
        local visit = visits[#visits]
        visit[1] = visit[1] + floor(ts) - self.paused_at
    end
    self.paused_at, self.saved_at = nil, boot
end

function Statistics:close(ts)
    ts = floor(ts)
    self:save(ts)
    self:leave(ts)
    self:save(ts)
end

function statistics.pages_left(ticks, page, page_count)
    local next_tick, is_start = nil, false
    for _, tick in ipairs(ticks) do
        if tick == page then is_start = true end
        if tick > page and (not next_tick or tick < next_tick) then next_tick = tick end
    end
    return next_tick and next_tick - page - 1 or page_count - page, is_start, next_tick
end

return statistics
