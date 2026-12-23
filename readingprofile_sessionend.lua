-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Will the reader stop before the chapter ends? A survival model of sittings.
Pure: no KOReader imports, no clock.

    m, discarded = sessionend.new(state, params)
    m:update({ elapsed_s })                      a sitting is over
    m:predict({ elapsed_s, left_s }) -> p_stop | nil
    m:state() -> table
    sessionend.check(params) -> true | nil, err

    elapsed_s    how long the sitting lasted, or has lasted so far, on the wall
    left_s       what the chapter still takes, or any other stretch of time

How it works. The model remembers how long the last sittings were. Of those that lasted
as long as this one, how many went on for left_s more? Each stands for lengths around
its own. A new reader starts from the lengths of a typical one, which count as a few
sittings of their own.

The time of day, and going on to a chapter end that is near, were tried and left out:
they made it no better.
]]

local sessionend = { NAME = "sessionend", VERSION = "sessionend-1" }

local Model = {}
Model.__index = Model

-- Name = { value, least, most }.
local PARAMS = {
    first_s = { 1500, 60, 36000 },     -- the middle sitting of a typical reader
    first_steep = { 2.5, 0.3, 20 },    -- how close others are to it: high is close
    first_count = { 2, 0.1, 100 },     -- it counts as so many sittings
    steep = { 4, 0.3, 50 },            -- the same around one remembered sitting
}

-- So many sittings are remembered: about two months, and few enough to ask on every page.
local REMEMBERED = 60
-- Shorter is only a look, longer than a day is a clock that was set.
local SHORTEST_S, LONGEST_S = 1, 86400
-- Nothing is certain.
local LEAST = 0.01

local function within(value, low, high)
    if type(value) == "number" and value >= low and value <= high then return value end
    return nil
end

function sessionend.check(params)
    if type(params) ~= "table" then return nil, "params must be a table" end
    if params.model ~= sessionend.NAME then return nil, "made for another model" end
    local version = within(params.weights_version, 1, 2 ^ 53 - 1)
    if not version or version % 1 ~= 0 then return nil, "weights_version must be a whole number from 1" end
    if type(params.params) ~= "table" then return nil, "params are missing" end
    for name in pairs(params.params) do
        if not PARAMS[name] then return nil, "unknown param" end
    end
    for name, param in pairs(PARAMS) do
        if not within(params.params[name], param[2], param[3]) then
            return nil, name .. " is missing or out of range"
        end
    end
    if params.tensors ~= nil and (type(params.tensors) ~= "table" or next(params.tensors) ~= nil) then
        return nil, "this model has no tensors"
    end
    return true
end

local function checked_copy(state)
    if type(state.lengths) ~= "table" then return nil end
    local copy, count = { lengths = {} }, 0
    for _ in pairs(state.lengths) do count = count + 1 end
    if count ~= #state.lengths or count > REMEMBERED then return nil end
    for i, length_s in ipairs(state.lengths) do
        copy.lengths[i] = within(length_s, SHORTEST_S, LONGEST_S)
        if not copy.lengths[i] then return nil end
    end
    return copy
end

function sessionend.new(state, params)
    if not sessionend.check(params) then params = nil end
    local m = setmetatable({ weights_version = params and params.weights_version }, Model)
    for name, param in pairs(PARAMS) do m[name] = params and params.params[name] or param[1] end
    local kept = type(state) == "table" and state.model_version == sessionend.VERSION
        and state.weights_version == m.weights_version and checked_copy(state) or nil
    m.s = kept or { lengths = {} }
    return m, state ~= nil and not kept
end

function Model:state()
    local copy = checked_copy(self.s)
    copy.model_version, copy.weights_version = sessionend.VERSION, self.weights_version
    return copy
end

function Model:update(sitting)
    local length_s = type(sitting) == "table" and within(sitting.elapsed_s, SHORTEST_S, LONGEST_S)
    if not length_s then return end
    local lengths = self.s.lengths
    lengths[#lengths + 1] = length_s
    if #lengths > REMEMBERED then table.remove(lengths, 1) end
end

-- The share of sittings around `middle_s` that last longer than `seconds`.
local function lasts(seconds, middle_s, steep)
    return 1 / (1 + (seconds / middle_s) ^ steep)
end

-- How many of the known sittings last longer than this.
function Model:lasting(seconds)
    local sum = self.first_count * lasts(seconds, self.first_s, self.first_steep)
    for _, length_s in ipairs(self.s.lengths) do sum = sum + lasts(seconds, length_s, self.steep) end
    return sum
end

function Model:predict(asked)
    if type(asked) ~= "table" then return nil end
    local elapsed_s, left_s = within(asked.elapsed_s, 0, LONGEST_S), within(asked.left_s, 0, 1e9)
    if not elapsed_s or not left_s then return nil end
    local stops = 1 - self:lasting(elapsed_s + left_s) / self:lasting(elapsed_s)
    return math.max(LEAST, math.min(1 - LEAST, stops))
end

return sessionend
