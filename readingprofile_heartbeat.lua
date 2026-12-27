-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The heartbeat of a book: the reader's pace along it, against their own pace in the same
book. Pure: no KOReader imports, no clock.

The sums, kept by the tally. Places are parts of the book from 0 to 1, so they hold when
the letters change:

    beat = heartbeat.new()        { pages, ms = { 40 numbers }, units = { 40 numbers } }
    heartbeat.add(beat, from, to, ms, units)          a page that was read
    heartbeat.add_to_sitting(beat, view, from, to, ms, join)
                                  the same page in its sitting, which began with `view`

What they say:

    heartbeat.screen(beat, title, say, C) -> a screen of the story | nil
        say(key, values) -> { key, values, variant }
    heartbeat.of(beat, C) -> { parts, fast|nil, longest|nil } | nil
        parts      40 of them: how many times as fast as the reader's own pace in this book,
                   or false where too little of it was read or is known
        fast       { from, to, percent }: the stretch read clearly faster than all the
                   rest. Percents of the book, and by how many percent less time it took
        longest    { from, to, read_s }: where the longest sitting went

Paces differ by chance alone, and the fastest of many stretches is always faster than the
rest. So a stretch must stand out against how much neighbouring parts differ anyway.
]]

local constants = require("readingprofile_constants")

local PARTS = 40

local heartbeat = { PARTS = PARTS }

function heartbeat.new()
    local beat = { pages = 0, ms = {}, units = {} }
    for i = 1, PARTS do beat.ms[i], beat.units[i] = 0, 0 end
    return beat
end

-- Whole numbers, and none is lost: so the sums are the same in any order.
local function spread(list, from, to, amount)
    local first = math.min(PARTS, math.floor(from * PARTS) + 1)
    local given = 0
    for i = first, PARTS do
        local share = to > from and math.min(1, (i / PARTS - from) / (to - from)) or 1
        if i == PARTS then share = 1 end
        local by_now = math.floor(amount * share + 0.5)
        list[i] = list[i] + by_now - given
        given = by_now
        if share >= 1 then return end
    end
end

function heartbeat.add(beat, from, to, ms, units)
    beat.pages = beat.pages + 1
    spread(beat.ms, from, to, ms)
    spread(beat.units, from, to, units)
end

-- now = { view, ms, from, to }, best = { ms, from, to }. A page that doesn't go on from
-- where the sitting is, a look at the notes for example, isn't part of its way.
function heartbeat.add_to_sitting(beat, view, from, to, ms, join)
    local now = beat.now
    if not now or now[1] ~= view then
        now = { view, 0, from, from }
        beat.now = now
    end
    if from > now[4] + join or to < now[3] - join then return end
    now[2], now[3], now[4] = now[2] + ms, math.min(now[3], from), math.max(now[4], to)
    if not beat.best or now[2] >= beat.best[1] then beat.best = { now[2], now[3], now[4] } end
end

local function median(list)
    local copy = {}
    for i, value in ipairs(list) do copy[i] = value end
    table.sort(copy)
    return copy[math.floor((#copy + 1) / 2)]
end

local function percent(part) return math.floor(100 * part + 0.5) end

-- paces: logarithms, false where nothing is known.
local function fastest(beat, paces, C)
    local sum, count, steps = 0, 0, {}
    for i = 1, PARTS do
        if paces[i] then
            sum, count = sum + paces[i], count + 1
            if i > 1 and paces[i - 1] then steps[#steps + 1] = math.abs(paces[i] - paces[i - 1]) end
        end
    end
    if count < C.BEAT_FAST_KNOWN or beat.pages < C.BEAT_FAST_PAGES or #steps == 0 then return nil end
    -- The difference of two has 1.41 times the spread of one.
    local noise = math.max(C.BEAT_LEAST_NOISE, 1.4826 * median(steps) / math.sqrt(2))

    local best, best_from, best_to
    for from = 1, PARTS do
        local here = 0
        for to = from, math.min(PARTS, from + C.BEAT_FAST_MOST) do
            if not paces[to] then break end
            here = here + paces[to]
            local n = to - from + 1
            if n >= C.BEAT_FAST_LEAST and count > n then
                local gain = here / n - (sum - here) / (count - n)
                local sure = gain / (noise * math.sqrt(1 / n + 1 / (count - n)))
                if gain >= math.log(C.BEAT_FAST_TIMES) and sure >= C.BEAT_SURE and (not best or sure > best) then
                    best, best_from, best_to = sure, from, to
                end
            end
        end
    end
    -- Longer than a stretch may be: then it is half of the book, not a part that stands out.
    if not best or best_to - best_from >= C.BEAT_FAST_MOST then return nil end
    local ms, units, rest_ms, rest_units = 0, 0, 0, 0
    for i = 1, PARTS do
        if i >= best_from and i <= best_to then
            ms, units = ms + beat.ms[i], units + beat.units[i]
        elseif paces[i] then
            rest_ms, rest_units = rest_ms + beat.ms[i], rest_units + beat.units[i]
        end
    end
    return { from = percent((best_from - 1) / PARTS), to = percent(best_to / PARTS),
        percent = percent(1 - ms / units * rest_units / rest_ms) }
end

function heartbeat.of(beat, C)
    C = C or constants.defaults
    if type(beat) ~= "table" then return nil end
    local read = {}
    for i = 1, PARTS do
        if beat.units[i] > 0 and beat.ms[i] > 0 then read[#read + 1] = beat.units[i] end
    end
    if #read == 0 then return nil end
    -- A part of which only the edge was read says nothing about it.
    local least = math.max(C.BEAT_PART_UNITS, C.BEAT_PART_SHARE * median(read))
    local ms, units, known, paces = 0, 0, 0, {}
    for i = 1, PARTS do
        paces[i] = beat.units[i] >= least and beat.ms[i] > 0 and math.log(beat.units[i] / beat.ms[i])
        if paces[i] then ms, units, known = ms + beat.ms[i], units + beat.units[i], known + 1 end
    end
    if known < C.BEAT_LEAST_KNOWN or beat.pages < C.BEAT_LEAST_PAGES then return nil end
    local parts = {}
    for i = 1, PARTS do parts[i] = paces[i] and math.exp(paces[i]) * ms / units end

    -- Pages behind the story are leafed through; they are drawn, but no news.
    for i = 1, PARTS do
        if beat.story_end and i / PARTS > beat.story_end then paces[i] = false end
    end
    local longest, best = nil, beat.best
    if best and best[1] >= C.BEAT_LONG_S * 1000 and best[3] - best[2] >= C.BEAT_LONG_LEAST
            and best[3] - best[2] <= C.BEAT_LONG_MOST then
        longest = { from = percent(best[2]), to = percent(best[3]), read_s = best[1] / 1000 }
    end
    return { parts = parts, fast = fastest(beat, paces, C), longest = longest }
end

-- One thing is said: the stretch if there is one, else the sitting, else neither.
function heartbeat.screen(beat, title, say, C)
    local it = heartbeat.of(beat, C)
    if not it then return nil end
    local key, v = "beat.plain", { title = title }
    if it.fast then
        key, v.from, v.to, v.percent = "beat.fast", it.fast.from, it.fast.to, it.fast.percent
    elseif it.longest then
        key, v.from, v.to, v.read_s = "beat.long", it.longest.from, it.longest.to, it.longest.read_s
    end
    return { id = "beat", size = "big", big = say(key .. ".big", v), says = { say(key .. ".s1", v) },
        pic = { kind = "beat", parts = it.parts }, cap = say("cap.beat", {}) }
end

return heartbeat
