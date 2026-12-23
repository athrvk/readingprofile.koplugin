-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Runs a small trained net forward, a slice at a time. Pure: no KOReader imports,
no clock.

    nn.check(spec, tensors) -> info | nil, err     do these weights fit this net? never raises
    net, err = nn.new(spec, tensors)               info and net.info: { inputs, outputs, multiplications }
    net:start(input) -> true | nil, err            input[0] .. input[inputs - 1]; it is copied
    net:step(multiplications) -> done              goes on for about this much work
    net:result() -> output | nil                   output[0] .. output[outputs - 1], until the next start
    net:run(input) -> output | nil, err            all at once

The spec is the shape of the net. It is part of the code of a model, never of a
model file: a file can only bring numbers for the sizes that the code expects.

    { input = { 1, 16, 16 },                       channels, rows, columns; or { n }
      { "conv", "c1", 8, size = 3, stride = 2, pad = 1 },
      { "relu" },
      { "maxpool", size = 2 },                     also "avgpool"
      { "dense", "d1", 1 },
      { "sigmoid" } }

"c1" and 8: the name, and how many channels or numbers come out. size, stride and
pad are one number for both directions. stride is 1 if absent (for pools: size),
pad is 0. The tensors are the same as in PyTorch, with _ for the dot:

    c1_weight  { out, in, size, size }     c1_bias  { out }
    d1_weight  { out, in }                 d1_bias  { out }

A conv doesn't turn its kernel around and pads with zeros. Pools have no padding.
Both leave out an edge that doesn't fill a whole step. Before a dense layer the
channels are laid out one after another, row by row. `bias = false`: without one.

`tensors` as a model file gives them: { [name] = { shape, data, scale } }, data from
0. With `scale` the numbers are whole (int8) and stand for number x scale.
]]

local ffi = require("ffi")

local floor, max, min, exp = math.floor, math.max, math.min, math.exp

local nn = {}

local Net = {}
Net.__index = Net

-- No net for an e-reader comes near these. They keep a slip in a spec from taking the memory.
local MAX_LAYERS = 64
local MAX_VALUES = 4e6
-- What a value costs that no weight is multiplied with, in multiplications.
local CHEAP = 0.25
local SIGMOID_COST = 8

local function whole(value, low, high)
    return type(value) == "number" and value >= low and value <= high and value % 1 == 0
end

-- The layers, checked and with all sizes filled in, or nil and the reason --------------

local function fits(tensors, name, shape)
    local tensor = tensors[name]
    if type(tensor) ~= "table" or type(tensor.shape) ~= "table" or tensor.data == nil then return false end
    if #tensor.shape ~= #shape then return false end
    for i, n in ipairs(shape) do
        if tensor.shape[i] ~= n then return false end
    end
    return tensor.scale == nil
        or type(tensor.scale) == "number" and tensor.scale > 0 and tensor.scale < math.huge
end

local function plan(spec, tensors)
    if type(spec) ~= "table" or type(tensors) ~= "table" then return nil, "a spec and tensors are needed" end
    local shape = spec.input
    if type(shape) ~= "table" or #shape ~= 1 and #shape ~= 3 then return nil, "input must be 1 or 3 numbers" end
    local size = 1
    for i = 1, #shape do
        if not whole(shape[i], 1, MAX_VALUES) then return nil, "input must be whole numbers" end
        size = size * shape[i]
    end
    if size > MAX_VALUES then return nil, "the input is too large" end
    if #spec < 1 or #spec > MAX_LAYERS then return nil, "no layers, or too many" end

    -- c, h, w: what goes into the next layer. h is nil once it is a plain list.
    local c, h, w = shape[1], shape[2], shape[3]
    local info = { inputs = size, multiplications = 0, layers = {}, largest = size }
    local used = {}
    for i, l in ipairs(spec) do
        if type(l) ~= "table" then return nil, "a layer must be a table" end
        local kind, name, out = l[1], l[2], l[3]
        local layer = { kind = kind, c = c, h = h, w = w, size_in = size }
        local where = "layer " .. i .. ": "
        local weight_shape
        if kind == "conv" or kind == "dense" then
            if type(name) ~= "string" then return nil, where .. "no name" end
            if not whole(out, 1, MAX_VALUES) then return nil, where .. "how much comes out?" end
        end
        if kind == "conv" or kind == "maxpool" or kind == "avgpool" then
            if not h then return nil, where .. "needs rows and columns" end
            local k, pad = l.size, l.pad or 0
            local stride = l.stride or kind == "conv" and 1 or k
            if not whole(k, 1, 1000) or not whole(stride, 1, 1000) then return nil, where .. "size or stride" end
            -- With more padding some outputs would see nothing but zeros.
            if not whole(pad, 0, k - 1) or pad > 0 and kind ~= "conv" then return nil, where .. "pad" end
            if h + 2 * pad < k or w + 2 * pad < k then return nil, where .. "larger than what goes in" end
            layer.k, layer.stride, layer.pad = k, stride, pad
            h, w = floor((h + 2 * pad - k) / stride) + 1, floor((w + 2 * pad - k) / stride) + 1
            if kind == "conv" then
                weight_shape, c = { out, c, k, k }, out
                layer.cost = layer.c * k * k * w -- of one row in one channel
            else
                layer.cost = CHEAP * k * k * w
            end
            layer.out_h, layer.out_w, layer.units = h, w, c * h
            size = c * h * w
        elseif kind == "dense" then
            weight_shape = { out, size }
            layer.cost, layer.units = size, out
            c, h, w, size = out, nil, nil, out
        elseif kind == "relu" or kind == "sigmoid" then
            layer.cost, layer.units = kind == "relu" and CHEAP or SIGMOID_COST, size
        else
            return nil, where .. "unknown kind"
        end
        if size > MAX_VALUES then return nil, where .. "too much comes out" end
        info.largest = max(info.largest, size)
        if weight_shape then
            info.multiplications = info.multiplications + layer.cost * layer.units
            local weight, bias = name .. "_weight", l.bias ~= false and name .. "_bias" or nil
            if used[weight] then return nil, where .. "the name is taken" end
            if not fits(tensors, weight, weight_shape) then return nil, where .. "the weights don't fit" end
            if bias and not fits(tensors, bias, { out }) then return nil, where .. "the bias doesn't fit" end
            used[weight] = true
            if bias then used[bias] = true end
            layer.weight, layer.bias = tensors[weight], bias and tensors[bias]
        end
        info.layers[i] = layer
    end
    -- A tensor nobody uses: the file is for another net.
    for name in pairs(tensors) do
        if not used[name] then return nil, "a tensor too many" end
    end
    info.outputs = size
    return info
end

local function facts(info)
    return { inputs = info.inputs, outputs = info.outputs, multiplications = info.multiplications }
end

function nn.check(spec, tensors)
    local info, err = plan(spec, tensors)
    if not info then return nil, err end
    return facts(info)
end

-- The work. Each function makes the units from..to-1 of its layer -------------------------
-- A unit is one row of one channel, one number of a dense layer, or one value.

local work = {}

function work.conv(l, x, y, from, to)
    local data, scale, bias = l.weight.data, l.weight.scale or 1, l.bias
    local bias_scale = bias and bias.scale or 1
    local k, stride, pad, w, h, out_w, out_h = l.k, l.stride, l.pad, l.w, l.h, l.out_w, l.out_h
    for unit = from, to - 1 do
        local channel = floor(unit / out_h)
        local at = unit * out_w
        for i = at, at + out_w - 1 do y[i] = 0 end
        local top = (unit - channel * out_h) * stride - pad
        for c = 0, l.c - 1 do
            local kernel = (channel * l.c + c) * k * k
            for ky = max(0, -top), min(k, h - top) - 1 do
                local line = (c * h + top + ky) * w
                for kx = 0, k - 1 do
                    local weight = data[kernel + ky * k + kx]
                    -- The columns for which this weight lies inside the picture.
                    local first = max(0, floor((pad - kx + stride - 1) / stride))
                    local last = min(out_w - 1, floor((w - 1 + pad - kx) / stride))
                    local source = line + kx - pad
                    for i = first, last do y[at + i] = y[at + i] + weight * x[source + i * stride] end
                end
            end
        end
        local plus = bias and bias.data[channel] * bias_scale or 0
        for i = at, at + out_w - 1 do y[i] = y[i] * scale + plus end
    end
end

function work.dense(l, x, y, from, to)
    local data, scale, bias = l.weight.data, l.weight.scale or 1, l.bias
    local bias_scale = bias and bias.scale or 1
    local n = l.size_in
    for unit = from, to - 1 do
        local at, sum = unit * n, 0
        for i = 0, n - 1 do sum = sum + data[at + i] * x[i] end
        y[unit] = sum * scale + (bias and bias.data[unit] * bias_scale or 0)
    end
end

local function pool(l, x, y, from, to, is_max)
    local k, stride, w, h, out_w, out_h = l.k, l.stride, l.w, l.h, l.out_w, l.out_h
    for unit = from, to - 1 do
        local channel = floor(unit / out_h)
        local source = (channel * h + (unit - channel * out_h) * stride) * w
        for i = 0, out_w - 1 do
            local corner = source + i * stride
            local value = is_max and x[corner] or 0
            for ky = 0, k - 1 do
                for j = corner + ky * w, corner + ky * w + k - 1 do
                    if is_max then value = max(value, x[j]) else value = value + x[j] end
                end
            end
            y[unit * out_w + i] = is_max and value or value / (k * k)
        end
    end
end

function work.maxpool(l, x, y, from, to) pool(l, x, y, from, to, true) end
function work.avgpool(l, x, y, from, to) pool(l, x, y, from, to, false) end

function work.relu(_, x, y, from, to)
    for i = from, to - 1 do y[i] = max(0, x[i]) end
end

function work.sigmoid(_, x, y, from, to)
    for i = from, to - 1 do y[i] = 1 / (1 + exp(-x[i])) end
end

-- The net -----------------------------------------------------------------------------------

function nn.new(spec, tensors)
    local info, err = plan(spec, tensors)
    if not info then return nil, err end
    -- x and y: what goes into a layer and what comes out, taking turns. Used again for every run.
    return setmetatable({ layers = info.layers, info = facts(info), unit = 0, is_done = false,
        x = ffi.new("float[?]", info.largest), y = ffi.new("float[?]", info.largest) }, Net)
end

function Net:start(input)
    self.at, self.unit, self.is_done = nil, 0, false
    if input == nil then return nil, "no input" end
    for i = 0, self.info.inputs - 1 do
        local value = tonumber(input[i])
        -- Infinity less itself is NaN, and NaN is never 0.
        if not value or value - value ~= 0 then return nil, "the input has something that is no number" end
        self.x[i] = value
    end
    self.at = 1
    return true
end

function Net:step(multiplications)
    local left = multiplications or math.huge
    while self.at do
        local layer = self.layers[self.at]
        -- At least one unit, or a tiny budget would never get anywhere.
        local count = min(layer.units - self.unit, max(1, floor(left / layer.cost)))
        work[layer.kind](layer, self.x, self.y, self.unit, self.unit + count)
        self.unit, left = self.unit + count, left - count * layer.cost
        if self.unit == layer.units then
            self.x, self.y = self.y, self.x
            self.at, self.unit = self.at + 1, 0
            if not self.layers[self.at] then self.at, self.is_done = nil, true end
        end
        if left <= 0 then break end
    end
    return self.at == nil
end

-- nil if it isn't finished, or if the numbers grew beyond what a float holds.
function Net:result()
    if not self.is_done then return nil end
    for i = 0, self.info.outputs - 1 do
        if self.x[i] - self.x[i] ~= 0 then return nil end
    end
    return self.x
end

function Net:run(input)
    local ok, err = self:start(input)
    if not ok then return nil, err end
    self:step()
    local output = self:result()
    if not output then return nil, "the numbers grew too large" end
    return output
end

return nn
