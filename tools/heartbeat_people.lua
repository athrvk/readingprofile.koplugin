-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
How often a fastest stretch is found in the books that made-up readers finished, and how
often in the same books with the paces of their pages shuffled, where there is none.

    luajit tools/heartbeat_people.lua file.jsonl ...

Prints sums, one a line: books finished, those with a picture, with a fastest stretch, with
a longest sitting; shuffled books, and those with a "fastest" stretch by chance alone.
]]

package.path = (arg[0]:match("^(.*)/tools/[^/]+$") or ".") .. "/?.lua;" .. package.path

local constants = require("readingprofile_constants")
local heartbeat = require("readingprofile_heartbeat")
local jsonl = require("readingprofile_jsonl")
local tally = require("readingprofile_tally")

local C = constants.defaults
local SHUFFLES = 10
local count = { finished = 0, pictures = 0, fast = 0, longest = 0, shuffled = 0, ["fast by chance"] = 0 }

local function plus(name) count[name] = count[name] + 1 end

local real_add, pages = heartbeat.add, {}
function heartbeat.add(beat, from, to, ms, units)
    pages[beat] = pages[beat] or {}
    table.insert(pages[beat], { from, to, ms, units })
    return real_add(beat, from, to, ms, units)
end

for _, path in ipairs(arg) do
    math.randomseed(7)
    local t = tally.new(nil, C)
    local last_ts
    pages = {}
    for line in io.lines(path) do
        local kind = line:match('^{"type":"([%w_]+)"')
        if kind ~= "header" then
            local row = assert(jsonl.decode(line))
            t:add(kind, row)
            if kind == "page_view" then last_ts = row.start_ts end
        end
    end
    local snap = t:snapshot(last_ts, 0)
    for id, book in pairs(snap.books) do
        if book.finished_day then
            plus("finished")
            local said = heartbeat.of(book.beat, C)
            if said then
                plus("pictures")
                if said.fast then plus("fast") end
                if said.longest then plus("longest") end
                local list = pages[t.s.beats[tostring(id)]]
                for _ = 1, SHUFFLES do
                    local beat, paces = heartbeat.new(), {}
                    beat.story_end = book.beat.story_end
                    for i, page in ipairs(list) do paces[i] = page[3] / page[4] end
                    for i = #paces, 2, -1 do
                        local other = math.random(i)
                        paces[i], paces[other] = paces[other], paces[i]
                    end
                    for i, page in ipairs(list) do real_add(beat, page[1], page[2], math.floor(paces[i] * page[4]), page[4]) end
                    local by_chance = heartbeat.of(beat, C)
                    if by_chance then plus("shuffled") end
                    if by_chance and by_chance.fast then plus("fast by chance") end
                end
            end
        end
    end
end

for name, n in pairs(count) do print(name, n) end
