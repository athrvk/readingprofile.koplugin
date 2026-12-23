-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Decides what the line about the chapter says: "Learning your reading speed", the time
left, sharp or rough, or that this is the last page. Gives a key and minutes; the words are made
elsewhere.
Pure: no KOReader imports, no clock, no memory.

    eta.chapter_line(a, C) -> { key, minutes|nil, about|nil }
    a = { mid_s|nil, low_s|nil, high_s|nil, learning, is_last_page }
    about = true: a rough time, to be said as one

The rules: docs/contracts.md.
]]

local constants = require("readingprofile_constants")

local eta = {}

-- Nobody plans by an end further away than a day.
local DAY_S = 86400
-- Up to this many minutes, steps of that many. Nobody reads for 1 h 23 min.
local STEPS = { { 60, 1 }, { 180, 5 }, { math.huge, 30 } }
local ROUGH_STEPS = { { 60, 5 }, { 120, 15 }, { math.huge, 30 } }

local function round(value, step)
    return math.floor(value / step + 0.5) * step
end

function eta.chapter_line(a, C)
    C = C or constants.defaults
    if type(a) ~= "table" then a = {} end
    if a.learning then return { key = "learning" } end
    local s = a.mid_s
    if type(s) ~= "number" or s ~= s or s <= 0 or s > DAY_S then return { key = "none" } end

    local about
    if a.is_last_page ~= true and type(a.low_s) == "number" and type(a.high_s) == "number"
        and a.high_s - a.low_s >= C.ROUGH_S and a.high_s > C.ROUGH_RATIO * a.low_s then
        if a.high_s > C.UNKNOWN_RATIO * a.low_s then return { key = "learning" } end
        about = true
    end
    local minutes
    for _i, step in ipairs(about and ROUGH_STEPS or STEPS) do
        minutes = math.max(1, round(s / 60, step[2]))
        if s / 60 <= step[1] then break end
    end
    return { key = a.is_last_page == true and "last_page" or "left", minutes = minutes, about = about }
end

return eta
